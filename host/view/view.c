/*
 * view: the dragster's camera viewer, live from the Teensy over USB or
 * playing back a run log from the SD card (lib/runlog/runlog.h).
 *
 * Usage: view                          live from /dev/ttyACM0
 *        view /dev/ttyACM1             live from another port
 *        view runs/run_7.log           play back a log; runs/run_7.csv is
 *                                      loaded with it if it exists
 *        view runs/run_7.log m.csv     ... with this metrics CSV
 *        view runs/run_7.csv           only the metrics, no frames
 *
 * Metrics: the robot writes whatever it tracks to a CSV next to the log
 * (format in csv.h). Every column becomes a plot; nothing in the viewer or
 * the log format needs to change when a metric is added.
 *
 * Both modes show the frame with the detected line, a timeline and plots of
 * the detection and the logged channels over time, and the detection
 * algorithms with a slider panel for their parameters:
 *
 *   live  the last LIVE_FRAMES frames are kept in memory with the PC's
 *         detection at the time and the sharpness (focus), so you can pause,
 *         scrub back and save them as a log (W).
 *   log   what the robot detected is drawn in orange; the selected PC
 *         algorithm runs on the same frame in teal. If it is the robot's
 *         algorithm it starts from the parameters stored in the log and should
 *         say "same"; a difference means the firmware and PC builds disagree.
 *         It also runs over the whole run in the background ("whole run" in
 *         the sidebar): the PC's offset is drawn in teal under the robot's, a
 *         "pc - robot px" plot shows the difference, and the timeline marks
 *         where they disagree. Changing a knob starts it again.
 *
 * Keys:  Space          live: pause / resume     log: play / pause
 *        [ / ] or , / .  playback speed (log; [ ] are read as typed characters,
 *                       so AltGr+8 / AltGr+9 on a Portuguese layout work too)
 *        Left / Right   previous / next frame (Shift: 10)   Home / End
 *        A / Shift+A    next / previous algorithm (last: all of them)
 *        D              detection on / off
 *        T              tuning panel on / off   F  focus meter on / off
 *        H              grey-level histogram on / off
 *        E / Shift+E    log: next / previous frame where the PC and the robot disagree
 *        R              reset the best sharpness (focus meter)
 *        Z              plots back to the whole buffer / run
 *        S              save the frame as a PGM (images/real/ if it exists)
 *        W              save the frames in the plot window as a log in runs/
 *        V / Shift+V    export the frames in the plot window as a video in exports/
 *                       (MP4 through ffmpeg, else BMP frames): the frame view with
 *                       the overlays, or with Shift the whole window. Esc stops it.
 *        P              save the algorithm's knobs to params/<algo>.txt, print C
 *        O              open another run (the .log files in runs/, newest first; first entry: live)
 *        B              pick run B to compare (log): its frame next to A's, its
 *                       lines in lavender under A's in every plot both have
 *        J / K          shift run B 10 ms earlier / later (Shift: 100 ms)
 *        C              live: camera control panel (exposure, gain, brightness,
 *                       contrast) in place of the tuning one; P then saves the
 *                       camera's settings (params/camera.txt, and a C table)
 *        Q / Esc        quit
 *   Tuning: Up / Down select a knob, - / = change it (Shift: 10x),
 *           Backspace reset it, X reset all.
 *   Mouse:  click or drag on the timeline or a plot to jump there; wheel over
 *           a plot zooms around the mouse, over the plot names it scrolls them;
 *           algorithm dropdown; drag a slider, wheel over it, right click resets.
 */
#define _POSIX_C_SOURCE 200809L         /* popen / pclose (export) */

#include <SDL3/SDL.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stddefer.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#include "linedet.h"
#include "camctl.h"
#include "pgm.h"
#include "runs.h"
#include "runlog.h"
#include "serial.h"
#include "source.h"
#include "tune.h"
#include "ui.h"

#define TIMEOUT_MS      1000
#define LIVE_FRAMES     1440            /* ~10 s at 144 fps, ~110 MB at 320x240 */
#define LIVE_SPAN_MS    5000.0f         /* plot window while following live */
#define SIDEBAR_W       480.0f
#define LABEL_W         200.0f          /* plot names + values column */
#define PLOT_H          46.0f           /* smallest plot; taller when there is room */
#define PLOT_H_MAX      150.0f
#define PLOT_GAP        4.0f
#define TIMELINE_H      14.0f

/* ---------- live: serial thread ---------- */

typedef struct {
    const char   *port;
    SDL_AtomicInt running;
    SDL_Mutex    *lock;
    /* protected by lock: */
    frame_t       latest;
    bool          fresh;                /* latest not yet picked up by the main thread */
    char          status[128];
    /* camera control (camctl.h): writes from the panel, registers read back */
    bool          cam_on;               /* panel open: keep the registers fresh */
    cam_op_t      cam_ops[CAM_MAX_OPS];
    int           n_cam_ops;
    uint8_t       cam_reg[256];
    bool          cam_have[256];
    char          cam_err[96];          /* "" while it works */
} shared_t;

#define CAM_POLL_MS     250             /* camera registers read this often while the panel is open */
#define CAM_TIMEOUT_MS  200

/* Serial thread: the panel's writes, then (every CAM_POLL_MS) its registers. */
static void cam_exchange(shared_t *s, int fd, uint64_t *last_poll) {
    cam_op_t ops[CAM_MAX_OPS];
    SDL_LockMutex(s->lock);
    const int  n_ops = s->n_cam_ops;
    const bool on = s->cam_on && s->cam_err[0] == '\0';
    memcpy(ops, s->cam_ops, sizeof ops);
    s->n_cam_ops = 0;
    SDL_UnlockMutex(s->lock);
    if (!on && n_ops == 0) return;

    uint8_t     got[256];
    bool        have[256] = {0};
    const char *err = NULL;
    for (int i = 0; i < n_ops && err == NULL; i++) {
        uint8_t v;
        if (serial_reg(fd, true, ops[i].reg, ops[i].val, &v, CAM_TIMEOUT_MS, &err)) {
            got[ops[i].reg] = v;
            have[ops[i].reg] = true;
        }
    }
    const uint64_t now = SDL_GetTicks();
    if (on && err == NULL && now - *last_poll >= CAM_POLL_MS) {
        *last_poll = now;
        for (int i = 0; i < cam_n_poll_regs && err == NULL; i++) {
            uint8_t v;
            const uint8_t reg = cam_poll_regs[i];
            if (serial_reg(fd, false, reg, 0, &v, CAM_TIMEOUT_MS, &err)) {
                got[reg] = v;
                have[reg] = true;
            }
        }
    }
    if (err != NULL) tcflush(fd, TCIFLUSH);     /* drop whatever half-answer is left */

    SDL_LockMutex(s->lock);
    for (int reg = 0; reg < 256; reg++) {
        if (!have[reg]) continue;
        bool pending = false;                   /* a newer value from the panel is queued: keep it */
        for (int i = 0; i < s->n_cam_ops; i++) pending |= s->cam_ops[i].reg == reg;
        if (pending) continue;
        s->cam_reg[reg] = got[reg];
        s->cam_have[reg] = true;
    }
    if (err != NULL) snprintf(s->cam_err, sizeof s->cam_err, "%s", err);
    SDL_UnlockMutex(s->lock);
}

static void set_status(shared_t *s, const char *msg) {
    SDL_LockMutex(s->lock);
    snprintf(s->status, sizeof s->status, "%s", msg);
    SDL_UnlockMutex(s->lock);
}

static int serial_thread(void *arg) {
    shared_t *s = arg;
    frame_t buf = {0};
    int fd = -1;
    char msg[128];
    uint64_t cam_poll = 0;

    while (SDL_GetAtomicInt(&s->running)) {
        if (fd == -1) {
            fd = serial_open(s->port, true);
            if (fd == -1) {
                snprintf(msg, sizeof msg, "waiting for %s ...", s->port);
                set_status(s, msg);
                SDL_Delay(500);
                continue;
            }
            set_status(s, "connected");
            SDL_LockMutex(s->lock);             /* maybe another firmware now: start over */
            memset(s->cam_have, 0, sizeof s->cam_have);
            s->cam_err[0] = '\0';
            SDL_UnlockMutex(s->lock);
        }

        const char *err;
        if (!serial_get_frame(fd, &buf, TIMEOUT_MS, false, &err)) {
            set_status(s, err);
            close(fd);                  /* reopen: also flushes half-read frames */
            fd = -1;
            SDL_Delay(200);
            continue;
        }

        /* Hand the frame over by swapping buffers: no copy, no allocation. */
        SDL_LockMutex(s->lock);
        frame_t tmp = s->latest;
        s->latest = buf;
        buf = tmp;
        s->fresh = true;
        snprintf(s->status, sizeof s->status, "streaming from %s", s->port);
        SDL_UnlockMutex(s->lock);

        cam_exchange(s, fd, &cam_poll);
    }

    if (fd != -1) close(fd);
    frame_free(&buf);
    return 0;
}

/* Sum of squared differences between horizontal neighbours: higher = sharper. */
static float sharpness(const uint8_t *y, int w, int h) {
    uint64_t sum = 0;
    for (int row = 0; row < h; row++) {
        const uint8_t *p = y + (size_t) row * (size_t) w;
        for (int x = 0; x + 1 < w; x++) {
            const int d = p[x + 1] - p[x];
            sum += (uint64_t) (d * d);
        }
    }
    return (float) sum;
}

/* ---------- re-detection of the whole run (log) ---------- */

/* The selected algorithm with the current knobs, run on every record of the
 * log a few ms per drawn frame, so it can be plotted next to what the robot
 * found. Starts again whenever the algorithm or a knob changes. */
enum { RR_TODO = 0, RR_NONE, RR_LOST, RR_FOUND };    /* NONE: no pixels logged */

typedef struct {
    int           algo;                 /* -1: not running (live, all, detection off) */
    line_params_t params;
    int           n, done;
    uint8_t      *state;                /* RR_* per record */
    float        *off;                  /* PC offset, NAN unless found */
    uint8_t      *buf;                  /* pixels of the record being detected */
    /* totals over the records done */
    int           robot_lost, pc_lost, disagree;
    int           both;                 /* records where both found the line */
    double        sum_abs;
    float         max_abs;
    int           max_at;               /* record of max_abs */
} rerun_t;

static rerun_t rerun = { .algo = -1 };

/* |pc - robot| above this, or one found the line and the other not: they disagree. */
#define RERUN_DIFF_PX 0.5f

static void rerun_free(rerun_t *rr) {
    free(rr->state);
    free(rr->off);
    free(rr->buf);
    *rr = (rerun_t){ .algo = -1 };
}

/* Start over if the algorithm or knobs differ from the last run; algo -1 stops. */
static void rerun_set(rerun_t *rr, const source_t *src, int algo, const line_params_t *p) {
    const int n = source_count(src);
    if (algo == rr->algo && n == rr->n && (algo < 0 || memcmp(p, &rr->params, sizeof *p) == 0)) return;
    if (rr->n != n || rr->state == NULL) {
        rerun_free(rr);
        rr->state = calloc((size_t) n + 1, 1);
        rr->off   = malloc(((size_t) n + 1) * sizeof *rr->off);
        rr->buf   = malloc((size_t) src->hdr.pixel_bytes + 1);
        if (rr->state == NULL || rr->off == NULL || rr->buf == NULL) {
            rerun_free(rr);
            return;
        }
        rr->n = n;
    }
    rr->algo = algo;
    if (p != NULL) rr->params = *p;
    rr->done = 0;
    memset(rr->state, RR_TODO, (size_t) n);
    for (int i = 0; i < n; i++) rr->off[i] = NAN;
    rr->robot_lost = rr->pc_lost = rr->disagree = rr->both = 0;
    rr->sum_abs = 0;
    rr->max_abs = 0;
    rr->max_at = -1;
}

/* Detect records until budget_ns is used up. */
static void rerun_step(rerun_t *rr, source_t *src, uint64_t budget_ns) {
    if (rr->algo < 0 || rr->done >= rr->n) return;
    const line_algo_t *algo = &line_algos[rr->algo];
    const int w = src->hdr.width, h = src->hdr.height;
    const uint64_t t0 = SDL_GetTicksNS();
    while (rr->done < rr->n && SDL_GetTicksNS() - t0 < budget_ns) {
        const int i = rr->done++;
        if (!source_read_pixels(src, i, rr->buf)) {
            rr->state[i] = RR_NONE;
            continue;
        }
        line_result_t res;
        algo->fn(rr->buf, w, h, &rr->params, &res, NULL);
        rr->state[i] = res.found ? RR_FOUND : RR_LOST;
        if (res.found) rr->off[i] = res.offset_px;

        const runlog_record_t *r = source_rec(src, i);
        const bool robot = (r->flags & RUNLOG_F_FOUND) != 0;
        rr->robot_lost += !robot;
        rr->pc_lost    += !res.found;
        if (robot && res.found) {
            const float d = fabsf(res.offset_px - r->offset_px);
            rr->both++;
            rr->sum_abs += d;
            if (d > rr->max_abs || rr->max_at < 0) { rr->max_abs = d; rr->max_at = i; }
            rr->disagree += d > RERUN_DIFF_PX;
        } else {
            rr->disagree += robot != res.found;
        }
    }
}

/* PC offset minus the robot's for record i; NAN if either has none. */
static float rerun_diff(const rerun_t *rr, const source_t *src, int i) {
    if (rr->algo < 0 || i >= rr->n || rr->state[i] != RR_FOUND) return NAN;
    const runlog_record_t *r = source_rec(src, i);
    return (r->flags & RUNLOG_F_FOUND) ? rr->off[i] - r->offset_px : NAN;
}

/* Does record i disagree (see RERUN_DIFF_PX)? Records not done yet don't. */
static bool rerun_disagrees(const rerun_t *rr, const source_t *src, int i) {
    if (rr->algo < 0 || i >= rr->n || rr->state[i] == RR_TODO || rr->state[i] == RR_NONE) return false;
    const bool robot = (source_rec(src, i)->flags & RUNLOG_F_FOUND) != 0;
    const bool pc = rr->state[i] == RR_FOUND;
    if (robot != pc) return true;
    return pc && fabsf(rerun_diff(rr, src, i)) > RERUN_DIFF_PX;
}

/* ---------- grey-level histogram ---------- */

typedef struct {
    uint32_t bin[256];
    uint32_t total, peak;
    int      min, max, otsu;
    float    mean, sat;                 /* sat: fraction at 0 or 255 */
} histo_t;

static void histo_make(histo_t *hs, const uint8_t *px, int w, int h) {
    memset(hs, 0, sizeof *hs);
    const size_t n = (size_t) w * (size_t) h;
    for (size_t i = 0; i < n; i++) hs->bin[px[i]]++;
    hs->total = (uint32_t) n;
    if (n == 0) return;

    double sum = 0;
    hs->min = 255;
    for (int v = 0; v < 256; v++) {
        if (hs->bin[v] == 0) continue;
        if (v < hs->min) hs->min = v;
        hs->max = v;
        if (hs->bin[v] > hs->peak) hs->peak = hs->bin[v];
        sum += (double) v * hs->bin[v];
    }
    hs->mean = (float) (sum / (double) n);
    hs->sat = (float) (hs->bin[0] + hs->bin[255]) / (float) n;

    /* Otsu: the split (dark < t) with the largest between-group variance. */
    double w0 = 0, sum0 = 0, best = -1;
    for (int t = 1; t < 256; t++) {
        w0 += hs->bin[t - 1];
        sum0 += (double) (t - 1) * hs->bin[t - 1];
        const double w1 = (double) n - w0;
        if (w0 == 0 || w1 == 0) continue;
        const double m0 = sum0 / w0, m1 = (sum - sum0) / w1;
        const double var = w0 * w1 * (m0 - m1) * (m0 - m1);
        if (var > best) { best = var; hs->otsu = t; }
    }
}

/* Bars on a square-root scale (so the floor's peak doesn't flatten the
 * line's), with the Otsu split and, if the algorithm uses one, the threshold. */
static void histo_draw(SDL_Renderer *r, const histo_t *hs, SDL_FRect area, int threshold) {
    ui_fill(r, area, UI_SURFACE_LOW);
    if (hs->total == 0) return;
    const float top = sqrtf((float) hs->peak);
    const float bw = area.w / 256.0f;
    SDL_SetRenderDrawColor(r, UI_MUTED.r, UI_MUTED.g, UI_MUTED.b, 255);
    for (int v = 0; v < 256; v++) {
        if (hs->bin[v] == 0) continue;
        const float bh = SDL_max(1.0f, area.h * sqrtf((float) hs->bin[v]) / top);
        SDL_RenderFillRect(r, &(SDL_FRect){ area.x + bw * (float) v, area.y + area.h - bh, SDL_max(1.0f, bw), bh });
    }
    if (threshold >= 0) {
        const float tx = area.x + bw * (float) threshold;
        ui_fill(r, (SDL_FRect){ tx - 1, area.y, 2, area.h }, UI_AMBER);
    }
    const float ox = area.x + bw * (float) hs->otsu;
    ui_fill(r, (SDL_FRect){ ox - 1, area.y, 2, area.h }, UI_CYAN);
}

/* ---------- plotted series ---------- */

/* What a plot shows: a value from the frame record, one of the log's own
 * channels, or a column of the metrics CSV. */
enum { S_OFFSET, S_HEADING, S_CONFIDENCE, S_LOOP, S_DETECT, N_FIXED };
typedef enum { SERIES_FIXED, SERIES_CHANNEL, SERIES_CSV, SERIES_PC } series_kind_t;
enum { PC_OFFSET, PC_DIFF };            /* SERIES_PC: from the re-detection */
#define MAX_SERIES (N_FIXED + 1 + RUNLOG_MAX_CHANNELS + 256)

typedef struct {
    char          name[CSV_NAME_LEN];
    SDL_Color     color;
    series_kind_t kind;
    int           index;                /* S_*, channel or CSV column */
} series_t;

static int make_series(const source_t *src, series_t *s) {
    static const char *const fixed[N_FIXED] = {
        "offset px", "heading deg", "confidence", "loop ms", "detect us",
    };
    const SDL_Color fixed_col[N_FIXED] = { UI_ORANGE, UI_AMBER, UI_MUTED, UI_RED, UI_MUTED };
    const SDL_Color col[] = { UI_TEAL, UI_GREEN, UI_BLUE, UI_AMBER_LIGHT, UI_CYAN, UI_ALGO_COLORS[4],
                              UI_ALGO_COLORS[5] };          /* not UI_ALGO_COLORS[3]: that's run B */
    const int n_col = (int) (sizeof col / sizeof col[0]);
    int n = 0, c_i = 0;

    if (!src->csv_only) {
        for (int k = 0; k < N_FIXED; k++) {
            s[n] = (series_t){ .color = fixed_col[k], .kind = SERIES_FIXED, .index = k };
            snprintf(s[n++].name, sizeof s[0].name, "%s", fixed[k]);
            if (k == S_OFFSET && !src->live) {     /* the PC's offset is drawn over the robot's */
                s[n] = (series_t){ .color = UI_TEAL, .kind = SERIES_PC, .index = PC_DIFF };
                snprintf(s[n++].name, sizeof s[0].name, "pc - robot px");
            }
        }
        const int n_ch = (int) (src->hdr.channel_count < RUNLOG_MAX_CHANNELS ? src->hdr.channel_count : RUNLOG_MAX_CHANNELS);
        for (int c = 0; c < n_ch; c++) {
            s[n] = (series_t){ .color = col[c_i++ % n_col], .kind = SERIES_CHANNEL, .index = c };
            snprintf(s[n++].name, sizeof s[0].name, "%s", src->hdr.channel[c]);
        }
    }
    for (int c = 0; c < src->csv.cols && n < MAX_SERIES; c++) {
        if (c == src->csv.key_col) continue;            /* the key is the time axis, not a metric */
        bool numeric = false;                           /* skip text-only columns */
        for (int r = 0; r < src->csv.rows && !numeric; r++) numeric = !isnan(csv_get(&src->csv, r, c));
        if (!numeric) continue;
        s[n] = (series_t){ .color = col[c_i++ % n_col], .kind = SERIES_CSV, .index = c };
        snprintf(s[n++].name, sizeof s[0].name, "%s", src->csv.name[c]);
    }
    return n;
}

static float series_value(const source_t *src, int i, const series_t *se) {
    if (se->kind == SERIES_CSV) return source_csv_value(src, i, se->index);
    if (se->kind == SERIES_PC) {
        if (se->index == PC_DIFF) return rerun_diff(&rerun, src, i);
        return rerun.algo >= 0 && i < rerun.n ? rerun.off[i] : NAN;
    }
    const runlog_record_t *r = source_rec(src, i);
    if (se->kind == SERIES_CHANNEL) return r->channel[se->index];
    const bool found = (r->flags & RUNLOG_F_FOUND) != 0;
    switch (se->index) {
    case S_OFFSET:     return found ? r->offset_px : NAN;
    case S_HEADING:    return found ? r->heading_deg : NAN;
    case S_CONFIDENCE: return found ? r->confidence : 0.0f;
    case S_LOOP:       return r->loop_us ? (float) r->loop_us / 1000.0f : NAN;
    default:           return r->detect_us ? (float) r->detect_us : NAN;
    }
}

static void format_value(char *out, size_t size, float v) {
    if (isnan(v))                 snprintf(out, size, "-");
    else if (fabsf(v) >= 1e5f)    snprintf(out, size, "%.3g", (double) v);
    else if (fabsf(v) >= 100.0f)  snprintf(out, size, "%.0f", (double) v);
    else if (fabsf(v) >= 10.0f)   snprintf(out, size, "%.1f", (double) v);
    else                          snprintf(out, size, "%.2f", (double) v);
}

/* The samples of one plot: one per record, or, for a CSV with its own
 * times next to a log, one per CSV row (metrics at full rate even when
 * frames were logged less often). */
typedef struct {
    const source_t *src;
    const series_t *se;
    bool            rows;               /* true: CSV rows on their own times */
    float           shift;              /* ms added to the times (run B) */
} samples_t;

static samples_t samples_of(const source_t *src, const series_t *se) {
    return (samples_t){ src, se, se->kind == SERIES_CSV && src->csv_timed, 0.0f };
}
static int   smp_count(const samples_t *s)        { return s->rows ? s->src->csv.rows : source_count(s->src); }
static float smp_t(const samples_t *s, int i)     { return (s->rows ? s->src->csv_t_ms[i] : source_t_ms(s->src, i)) + s->shift; }
static float smp_v(const samples_t *s, int i)     { return s->rows ? csv_get(&s->src->csv, i, s->se->index)
                                                                   : series_value(s->src, i, s->se); }
static int   smp_first(const samples_t *s, float t) {
    t -= s->shift;
    if (!s->rows) return source_index_at(s->src, t);
    const int i = source_csv_row_at(s->src, t);
    return i < 0 ? 0 : i;
}

/* Value shown next to the plot: at the record, or the last row before it. */
static float value_at(const source_t *src, const series_t *se, int idx) {
    const samples_t s = samples_of(src, se);
    if (!s.rows) return series_value(src, idx, se);
    const int row = source_csv_row_at(src, source_t_ms(src, idx));
    return row < 0 ? NAN : csv_get(&src->csv, row, se->index);
}

/* Lowest and highest value of the samples in [v0, v1]. */
static void plot_range(const samples_t *sm, float v0, float v1, float *lo, float *hi) {
    const int n = smp_count(sm);
    for (int i = smp_first(sm, v0); i < n; i++) {
        const float t = smp_t(sm, i);
        if (isnan(t)) continue;
        if (t > v1) break;
        const float v = smp_v(sm, i);
        if (isnan(v)) continue;
        *lo = fminf(*lo, v);
        *hi = fmaxf(*hi, v);
    }
}

/* The samples as a line: min/max of the samples under each pixel column. */
static void plot_line(SDL_Renderer *r, const samples_t *sm, SDL_Color color, SDL_FRect area,
                      float v0, float v1, float lo, float hi) {
    const float span = hi - lo;
    const int n = smp_count(sm);
    SDL_SetRenderDrawColor(r, color.r, color.g, color.b, 255);
    const int cols = (int) area.w;
    bool  have_prev = false;
    float prev_x = 0, prev_y = 0;
    int   i = smp_first(sm, v0);
    for (int c = 0; c < cols; c++) {
        const float ta = v0 + (v1 - v0) * (float) c / (float) cols;
        const float tb = v0 + (v1 - v0) * (float) (c + 1) / (float) cols;
        float clo = INFINITY, chi = -INFINITY, cfirst = NAN, clast = NAN;
        while (i < n && (isnan(smp_t(sm, i)) || smp_t(sm, i) < tb)) {
            const float t = smp_t(sm, i);
            const float v = smp_v(sm, i);
            if (!isnan(t) && t >= ta && !isnan(v)) {
                if (isnan(cfirst)) cfirst = v;
                clast = v;
                clo = fminf(clo, v);
                chi = fmaxf(chi, v);
            }
            i++;
        }
        if (isnan(cfirst)) continue;
        const float x = area.x + (float) c;
        const float yf = area.y + area.h * (hi - cfirst) / span;
        if (have_prev) SDL_RenderLine(r, prev_x, prev_y, x, yf);    /* across empty columns too */
        SDL_RenderLine(r, x, area.y + area.h * (hi - chi) / span, x, area.y + area.h * (hi - clo) / span);
        prev_x = x;
        prev_y = area.y + area.h * (hi - clast) / span;
        have_prev = true;
    }
}

/* A line in a plot: samples and colour. */
typedef struct {
    samples_t s;
    SDL_Color color;
} layer_t;

/* Layers over the window [v0, v1] ms on one scale that fits them all; the
 * first is drawn last, on top (where they match it keeps its colour). */
static void draw_plot(SDL_Renderer *r, const layer_t *ly, int n_ly, SDL_FRect area,
                      float v0, float v1, float *out_lo, float *out_hi) {
    ui_fill(r, area, UI_SURFACE_LOW);

    float lo = INFINITY, hi = -INFINITY;
    for (int k = 0; k < n_ly; k++) plot_range(&ly[k].s, v0, v1, &lo, &hi);
    if (lo > hi) { lo = 0; hi = 1; }
    if (hi - lo < 1e-6f) { lo -= 0.5f; hi += 0.5f; }
    const float m = 0.08f * (hi - lo);
    lo -= m;
    hi += m;
    *out_lo = lo;
    *out_hi = hi;

    if (lo < 0.0f && hi > 0.0f) {
        const float zy = area.y + area.h * (hi / (hi - lo));
        ui_line(r, area.x, zy, area.x + area.w, zy, UI_LINE_SOFT);
    }
    for (int k = n_ly - 1; k >= 0; k--) plot_line(r, &ly[k].s, ly[k].color, area, v0, v1, lo, hi);
}

/* "+12.3 px  -4.5 deg  0.98" (heading "-" if the algorithm gives none) */
static void format_result(char *out, size_t size, const line_result_t *r) {
    char hd[24] = "-";
    if (!isnan(r->heading_deg)) snprintf(hd, sizeof hd, "%+.1f", (double) r->heading_deg);
    snprintf(out, size, "%+.1f px  %s deg  %.2f", (double) r->offset_px, hd, (double) r->confidence);
}

/* ---------- small helpers ---------- */

static bool is_regular_file(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static bool is_dir(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static bool ensure_dir(const char *dir) {
    if (mkdir(dir, S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH) == 0 || errno == EEXIST) return true;
    perror(dir);
    return false;
}

/* Length of path without its extension: "runs/run_7.log" -> 10 */
static size_t stem_len(const char *path) {
    const char *slash = strrchr(path, '/');
    const char *dot = strrchr(path, '.');
    return dot != NULL && (slash == NULL || dot > slash) ? (size_t) (dot - path) : strlen(path);
}

/* "runs/run_7.log" -> "run_7" */
static void base_name(const char *path, char *out, size_t size) {
    const char *b = strrchr(path, '/');
    b = b ? b + 1 : path;
    snprintf(out, size, "%.*s", (int) strcspn(b, "."), b);
}

/* First free runs/<prefix>_NNN.log */
static void next_log_name(const char *prefix, char *out, size_t size) {
    for (int i = 0; i < 1000; i++) {
        snprintf(out, size, "runs/%s_%03d.log", prefix, i);
        if (access(out, F_OK) != 0) return;
    }
}

/* ---------- export: a cut of the run as a video ---------- */

/* Steps through records first..last, one per drawn frame, and after each is
 * drawn reads back rect (the frame view, or the whole window) and pipes it to
 * ffmpeg as raw RGBA. Without ffmpeg the frames are saved as BMPs in a folder. */
typedef struct {
    bool      on;
    int       first, last, cur;         /* logical indexes */
    uint32_t  first_seq;                /* live: the buffer moves, so keep seqs */
    SDL_Rect  rect;                     /* pixels read back, even width and height */
    FILE     *pipe;                     /* ffmpeg, or NULL: BMP frames */
    uint8_t  *buf;                      /* one frame for ffmpeg, always rect.w x rect.h RGBA */
    bool      warned;                   /* read back a different size once */
    char      out[256];                 /* the .mp4, or the BMP folder */
    int       written;
    bool      failed;
} export_t;

static bool have_ffmpeg(void) {
    return system("command -v ffmpeg >/dev/null 2>&1") == 0;
}

/* First free exports/<base>_NNN<ext> */
static void next_export_name(const char *base, const char *ext, char *out, size_t size) {
    for (int i = 0; i < 1000; i++) {
        snprintf(out, size, "exports/%s_%03d%s", base, i, ext);
        if (access(out, F_OK) != 0) return;
    }
}

static bool export_start(export_t *x, const char *base, int first, int last, uint32_t first_seq,
                         SDL_Rect rect, float fps) {
    memset(x, 0, sizeof *x);
    if (!ensure_dir("exports")) return false;
    rect.w &= ~1;                       /* yuv420p wants even sizes */
    rect.h &= ~1;
    if (rect.w < 16 || rect.h < 16) return false;
    x->rect = rect;
    x->first = first;
    x->last = last;
    x->cur = first;
    x->first_seq = first_seq;
    if (fps < 1.0f) fps = 1.0f;
    if (fps > 240.0f) fps = 240.0f;

    if (have_ffmpeg()) {
        next_export_name(base, ".mp4", x->out, sizeof x->out);
        char cmd[768];
        snprintf(cmd, sizeof cmd,
                 "ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgba -s %dx%d -framerate %.3f -i - "
                 "-c:v libx264 -pix_fmt yuv420p -crf 18 -movflags +faststart '%s'",
                 rect.w, rect.h, (double) fps, x->out);
        x->buf = malloc((size_t) rect.w * (size_t) rect.h * 4);
        if (x->buf == NULL) return false;
        x->pipe = popen(cmd, "w");
        if (x->pipe == NULL) {
            perror("ffmpeg");
            free(x->buf);
            x->buf = NULL;
            return false;
        }
    } else {
        next_export_name(base, "", x->out, sizeof x->out);
        if (!ensure_dir(x->out)) return false;
        fprintf(stderr, "ffmpeg not found: writing BMP frames to %s/\n", x->out);
    }
    x->on = true;
    printf("exporting %d frames (%dx%d, %.1f fps) to %s ...\n", last - first + 1, rect.w, rect.h, (double) fps, x->out);
    fflush(stdout);
    return true;
}

/* Read back what was just drawn; false if writing failed. */
static bool export_frame(export_t *x, SDL_Renderer *r) {
    SDL_Surface *shot = SDL_RenderReadPixels(r, &x->rect);
    if (shot == NULL) {
        fprintf(stderr, "SDL_RenderReadPixels: %s\n", SDL_GetError());
        return false;
    }
    defer SDL_DestroySurface(shot);
    bool ok;
    if (x->pipe != NULL) {
        SDL_Surface *rgba = SDL_ConvertSurface(shot, SDL_PIXELFORMAT_RGBA32);
        if (rgba == NULL) return false;
        defer SDL_DestroySurface(rgba);
        /* SDL clips the read to the viewport, so the surface can come back
         * smaller (e.g. the window shrank): ffmpeg still gets whole frames of
         * the size it was told, black where nothing was read. */
        if ((rgba->w != x->rect.w || rgba->h != x->rect.h) && !x->warned) {
            fprintf(stderr, "export: read back %dx%d of %dx%d at (%d,%d); padding with black\n",
                    rgba->w, rgba->h, x->rect.w, x->rect.h, x->rect.x, x->rect.y);
            x->warned = true;
        }
        const size_t row = (size_t) x->rect.w * 4;
        memset(x->buf, 0, row * (size_t) x->rect.h);
        const int cw = SDL_min(rgba->w, x->rect.w), ch = SDL_min(rgba->h, x->rect.h);
        for (int y = 0; y < ch; y++)
            memcpy(x->buf + (size_t) y * row, (const uint8_t *) rgba->pixels + (size_t) y * (size_t) rgba->pitch, (size_t) cw * 4);
        ok = fwrite(x->buf, row, (size_t) x->rect.h, x->pipe) == (size_t) x->rect.h;
    } else {
        char name[300];
        snprintf(name, sizeof name, "%s/frame_%05d.bmp", x->out, x->written);
        ok = SDL_SaveBMP(shot, name);
        if (!ok) fprintf(stderr, "%s: %s\n", name, SDL_GetError());
    }
    if (ok) x->written++;
    return ok;
}

static void export_finish(export_t *x, bool cancelled) {
    if (!x->on) return;
    x->on = false;
    bool ok = !x->failed;
    if (x->pipe != NULL) ok = pclose(x->pipe) == 0 && ok;
    x->pipe = NULL;
    free(x->buf);
    x->buf = NULL;
    if (cancelled)  printf("export cancelled: %s (%d frames)\n", x->out, x->written);
    else if (ok)    printf("exported %s (%d frames)\n", x->out, x->written);
    else            fprintf(stderr, "export to %s failed\n", x->out);
    fflush(stdout);
}

/* ---------- frame stats (VIEW_STATS=1), to compare with gview's GVIEW_STATS ---------- */

typedef struct {
    bool     on;
    uint64_t t0;                        /* start of this 2 s window, ns */
    int      n;
    uint64_t build, present;            /* sums, ns */
    uint64_t max_build, max_present;
} stats_t;

/* build: events + drawing; present: SDL_RenderPresent (includes the vsync wait). */
static void stats_add(stats_t *s, uint64_t build, uint64_t present) {
    if (!s->on) return;
    s->n++;
    s->build += build;
    s->present += present;
    if (build > s->max_build) s->max_build = build;
    if (present > s->max_present) s->max_present = present;
    const uint64_t now = SDL_GetTicksNS();
    if (now - s->t0 < 2000000000u) return;
    const double el = (double) (now - s->t0) / 1e9;
    printf("%5.1f fps  build avg %5.2f max %5.2f ms  present avg %5.2f max %5.2f ms\n",
           (double) s->n / el, (double) s->build / 1e6 / s->n, (double) s->max_build / 1e6,
           (double) s->present / 1e6 / s->n, (double) s->max_present / 1e6);
    fflush(stdout);
    *s = (stats_t){ .on = true, .t0 = now };
}

/* ---------- main ---------- */

/* Sidebar tabs. */
enum { TAB_DETECT, TAB_CAMERA, TAB_RUN, TAB_KEYS, N_TABS };

/* What stays when another run is loaded: the switches, the run list and run B. */
typedef struct {
    char        live_port[256];
    bool        detect_on;
    int         tab;                    /* sidebar tab, TAB_* */
    run_menu_t  menu;
    /* run B, drawn under run A to compare them */
    bool        b_open;
    char        b_path[512], b_csv[530];
    source_t    b;
    float       b_shift;                /* ms: B's time = A's time - b_shift */
    int         b_gen;                  /* changes whenever B does */
    ui_image_t  b_image;
    uint32_t    b_shown_seq;
} keep_t;

/* Open path as run B ("" or NULL: no B). */
static void b_load(keep_t *k, const char *path) {
    if (k->b_open) source_close(&k->b);
    k->b_open = false;
    k->b_path[0] = '\0';
    k->b_shift = 0;
    k->b_shown_seq = UINT32_MAX;
    k->b_gen++;
    if (path == NULL || path[0] == '\0') return;
    snprintf(k->b_path, sizeof k->b_path, "%s", path);
    if (!source_open_log(&k->b, k->b_path)) {
        source_close(&k->b);
        k->b_path[0] = '\0';
        return;
    }
    snprintf(k->b_csv, sizeof k->b_csv, "%.*s.csv", (int) stem_len(k->b_path), k->b_path);
    if (is_regular_file(k->b_csv)) source_attach_csv(&k->b, k->b_csv);
    k->b_open = true;
}

static void keep_close(keep_t *k) {
    b_load(k, NULL);
    ui_image_destroy(&k->b_image);
    runs_free(&k->menu.list);
}

/* The same series in another run: fixed ones by kind, the rest by name. */
static int match_series(const series_t *se, const series_t *list, int n) {
    if (se->kind == SERIES_PC) return -1;           /* the re-detection is run A's only */
    for (int k = 0; k < n; k++)
        if (list[k].kind == se->kind &&
            (se->kind == SERIES_FIXED ? list[k].index == se->index : strcmp(list[k].name, se->name) == 0))
            return k;
    return -1;
}

/* Run B's record at run A's time t_a, -1 if B has none then. */
static int b_index_at(const keep_t *k, float t_a) {
    if (!k->b_open) return -1;
    const int n = source_count(&k->b);
    const float t = t_a - k->b_shift;
    if (n == 0 || t < source_t_ms(&k->b, 0) - 1.0f || t > source_t_ms(&k->b, n - 1) + 1.0f) return -1;
    return source_index_at(&k->b, t);
}

#define B_COLOR ((SDL_Color){ 0xd2, 0xa8, 0xd6, 0xff })     /* run B, in every plot */

/* One run in the window until another is picked: 1 = next holds the path to
 * open ("" = live), 0 = quit, -1 = arg can't be opened. */
static int session(SDL_Window *win, SDL_Renderer *ren, const char *arg, const char *csv_arg,
                   keep_t *keep, char *next, size_t next_size) {
    const bool  live = !is_regular_file(arg);
    const size_t arg_len = strlen(arg);
    const bool  csv_only = !live && arg_len > 4 && SDL_strcasecmp(arg + arg_len - 4, ".csv") == 0;

    source_t src;
    if (live) {
        source_init_live(&src, LIVE_FRAMES);
        src.hdr.channel_count = 1;
        snprintf(src.hdr.channel[0], RUNLOG_NAME_LEN, "sharpness");
    } else if (csv_only ? !source_open_csv(&src, arg) : !source_open_log(&src, arg)) {
        source_close(&src);
        return -1;
    }
    defer source_close(&src);

    /* The metrics CSV: given, or next to the log with the same name. */
    char csv_path[512] = "";
    if (!live && !csv_only) {
        if (csv_arg) snprintf(csv_path, sizeof csv_path, "%s", csv_arg);
        else          snprintf(csv_path, sizeof csv_path, "%.*s.csv", (int) stem_len(arg), arg);
        if (is_regular_file(csv_path)) source_attach_csv(&src, csv_path);
        else if (csv_arg) fprintf(stderr, "%s: not found\n", csv_path);
    }

    tune_t tune;
    tune_init(&tune);
    const int n_algos = tune.n_algos;
    if (n_algos == 0) {
        fprintf(stderr, "no algorithms in line_algos[]\n");
        return -1;
    }

    /* Log: the robot's algorithm and parameters; the PC starts from them. */
    int robot_algo = -1;
    const line_params_t *robot_params = &line_params_default;
    if (!live) {
        for (int a = 0; a < n_algos; a++)
            if (strcmp(line_algos[a].name, src.hdr.algo) == 0) robot_algo = a;
        if (src.hdr.params_bytes == sizeof(line_params_t)) {
            robot_params = &src.hdr.params;
            if (robot_algo >= 0) *tune_params(&tune, robot_algo) = src.hdr.params;
        }
    }

    char title[600];
    snprintf(title, sizeof title, "view - %s", arg);
    SDL_SetWindowTitle(win, title);
    int result = 0;

    /* Live: the serial thread. */
    shared_t shared = { .port = arg };
    SDL_SetAtomicInt(&shared.running, 1);
    SDL_Thread *thread = NULL;
    frame_t incoming = {0};
    defer frame_free(&incoming);
    if (live) {
        shared.lock = SDL_CreateMutex();
        if (shared.lock == NULL) {
            fprintf(stderr, "SDL_CreateMutex: %s\n", SDL_GetError());
            return -1;
        }
        thread = SDL_CreateThread(serial_thread, "serial", &shared);
        if (thread == NULL) {
            fprintf(stderr, "SDL_CreateThread: %s\n", SDL_GetError());
            SDL_DestroyMutex(shared.lock);
            return -1;
        }
    }
    /* Stop and join the thread before its mutex and buffers go. */
    defer {
        if (thread) {
            SDL_SetAtomicInt(&shared.running, 0);
            SDL_WaitThread(thread, NULL);
        }
        if (shared.lock) SDL_DestroyMutex(shared.lock);
        frame_free(&shared.latest);
    }

    ui_image_t image = {0};
    defer ui_image_destroy(&image);

    series_t series[MAX_SERIES];
    const int n_series = make_series(&src, series);
    int n_csv_series = 0;
    for (int k = 0; k < n_series; k++) n_csv_series += series[k].kind == SERIES_CSV;

    /* Position and playback. */
    uint32_t cur_seq   = 0;             /* record shown (seq stays put as live frames come and go) */
    uint32_t shown_seq = UINT32_MAX;    /* record whose pixels are in the texture */
    bool     paused    = !live;         /* live: frozen buffer; log: not playing */
    float    play_t    = 0;
    static const float speeds[] = { 0.05f, 0.1f, 0.25f, 0.5f, 1.0f, 2.0f, 4.0f };
    const int n_speeds = (int) (sizeof speeds / sizeof speeds[0]);
    int      speed_i   = 4;
    float    view0 = 0, view1 = live ? LIVE_SPAN_MS : 1;    /* plot window, ms */
    bool     view_set  = live;          /* log: set to the whole run on the first frame */
    int      plot_first = 0;
    bool     scrubbing = false;
    SDL_FRect timeline = {0}, plots = {0}, labels = {0};
    SDL_Rect  frame_rect = {0};         /* the frame view (A and B), for export */
    export_t  exp;
    memset(&exp, 0, sizeof exp);
    defer export_finish(&exp, true);
    uint64_t last_tick = SDL_GetTicks();

    /* Detection and display state. */
    bool           detect_on   = keep->detect_on;
    int            algo_sel    = robot_algo >= 0 ? robot_algo : 0;     /* n_algos = all */
    algo_menu_t    menu        = { .n_algos = n_algos, .extra = "all (compare)" };
    ui_detection_t det[TUNE_MAX_ALGOS];
    memset(det, 0, sizeof det);
    bool           det_dirty   = true;
    float          sharp = 0, best = 0;
    SDL_FRect      tab_rect[N_TABS] = {0};
    cam_t          cam;
    cam_init(&cam);
    char           cam_err[96] = "";
    defer {
        keep->detect_on   = detect_on;
    }
    const bool b_allowed = !live && !csv_only;      /* run B next to a log */
    series_t   b_series[MAX_SERIES];
    int        n_b_series = 0, b_gen_seen = -1;
    int        b_match[MAX_SERIES];
    ui_image_t *b_image = &keep->b_image;
    keep->b_shown_seq = UINT32_MAX;
    histo_t        histo;
    memset(&histo, 0, sizeof histo);
    defer rerun_free(&rerun);
    const uint8_t *px = NULL;           /* pixels of the shown record */

    /* Live stats. */
    char     status[128] = "";
    int      frames_this_second = 0;
    float    fps = 0;
    uint64_t fps_t0 = SDL_GetTicks();
    uint32_t last_us = 0;
    char     line[300];

    stats_t stats = { .on = getenv("VIEW_STATS") != NULL, .t0 = SDL_GetTicksNS() };
    for (;;) {
        const uint64_t frame_t0 = SDL_GetTicksNS();
        bool single = algo_sel < n_algos;
        tune_select(&tune, single ? algo_sel : -1);
        const line_params_t *cur = single ? tune_params(&tune, algo_sel) : NULL;
        int n = source_count(&src);
        int idx = source_find_seq(&src, cur_seq);
        int new_idx = idx;
        bool jumped = false;            /* stepping/scrubbing: leave live follow */

        /* ---------- events ---------- */
        bool quit = false;
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_EVENT_QUIT) quit = true;
            SDL_ConvertEventToRenderCoordinates(ren, &e);

            const char *picked;
            run_menu_for_t picked_for;
            if (run_menu_event(&keep->menu, ren, &e, b_allowed, live ? "" : src.path, keep->b_path,
                               &picked, &picked_for)) {
                menu.open = false;
                if (picked != NULL && picked_for == RUN_MENU_B) b_load(keep, picked);
                if (picked != NULL && picked_for == RUN_MENU_A && (live ? picked[0] != '\0' : strcmp(picked, src.path) != 0)) {
                    snprintf(next, next_size, "%s", picked);
                    result = 1;
                    quit = true;
                }
                continue;
            }
            const int before = algo_sel;
            if (algo_menu_event(&menu, ren, &e, &algo_sel)) {
                if (algo_sel != before) det_dirty = true;
                continue;
            }
            if (e.type == SDL_EVENT_MOUSE_BUTTON_DOWN && e.button.button == SDL_BUTTON_LEFT) {
                int hit = -1;
                for (int t = 0; t < N_TABS; t++) if (ui_in_rect(&tab_rect[t], e.button.x, e.button.y)) hit = t;
                if (hit >= 0) { keep->tab = hit; continue; }
            }
            if (live && keep->tab == TAB_CAMERA && cam_event(&cam, ren, &e, true)) continue;
            if (keep->tab == TAB_DETECT && tune_event(&tune, ren, &e, true)) {
                det_dirty = true;
                continue;
            }

            switch (e.type) {
            case SDL_EVENT_MOUSE_BUTTON_DOWN:
                if (e.button.button == SDL_BUTTON_LEFT && n > 0 && !exp.on &&
                    (ui_in_rect(&timeline, e.button.x, e.button.y) || ui_in_rect(&plots, e.button.x, e.button.y)))
                    scrubbing = true;
                break;
            case SDL_EVENT_MOUSE_BUTTON_UP:
                if (e.button.button == SDL_BUTTON_LEFT) scrubbing = false;
                break;
            case SDL_EVENT_MOUSE_WHEEL: {
                float mx, my;
                ui_mouse(ren, &mx, &my);
                if (ui_in_rect(&labels, mx, my)) {
                    plot_first += e.wheel.y < 0.0f ? 1 : -1;
                } else if (ui_in_rect(&plots, mx, my) && e.wheel.y != 0.0f && n > 1) {
                    const float t_lo = source_t_ms(&src, 0), t_hi = source_t_ms(&src, n - 1);
                    const float f  = e.wheel.y > 0.0f ? 0.8f : 1.25f;
                    float a, b;
                    if (live && !paused) {          /* following: keep the right edge on "now" */
                        b = view1;
                        a = b - (view1 - view0) * f;
                    } else {
                        const float tm = view0 + (view1 - view0) * (mx - plots.x) / plots.w;
                        a = tm - (tm - view0) * f;
                        b = tm + (view1 - tm) * f;
                    }
                    if (b - a < 20.0f) { const float c = (a + b) / 2; a = c - 10; b = c + 10; }
                    if (b - a > t_hi - t_lo && !live) { a = t_lo; b = t_hi; }
                    if (a < t_lo && !(live && !paused)) { b += t_lo - a; a = t_lo; }
                    if (b > t_hi && !(live && !paused)) { a -= b - t_hi; b = t_hi; }
                    view0 = a;
                    view1 = b;
                }
                break;
            }
            case SDL_EVENT_TEXT_INPUT:
                /* The character typed, whatever keys it took on this layout. */
                if (strcmp(e.text.text, "[") == 0 && speed_i > 0)            speed_i--;
                if (strcmp(e.text.text, "]") == 0 && speed_i < n_speeds - 1) speed_i++;
                break;
            case SDL_EVENT_KEY_DOWN: {
                const SDL_Keycode k = e.key.key;
                const int step = (e.key.mod & SDL_KMOD_SHIFT) ? 10 : 1;
                if (exp.on) {                   /* exporting: Esc or Q stops it, nothing else */
                    if (k == SDLK_ESCAPE || k == SDLK_Q) {
                        export_finish(&exp, true);
                        SDL_SetWindowTitle(win, title);
                    }
                    break;
                }
                if (k == SDLK_V && n > 0 && !csv_only) {
                    /* What the plots show: the frame view, or with Shift the whole window. */
                    const int a = source_index_at(&src, view0);
                    int b = source_index_at(&src, view1);
                    if (b < a) b = a;
                    const float span = source_t_ms(&src, b) - source_t_ms(&src, a);
                    const float fps = b > a && span > 0 ? (float) (b - a) * 1000.0f / span : 20.0f;
                    int ow, oh;
                    SDL_GetRenderOutputSize(ren, &ow, &oh);
                    const SDL_Rect whole = { 0, 0, ow, oh };
                    SDL_Rect rc = whole;            /* never outside the window */
                    if (!(e.key.mod & SDL_KMOD_SHIFT) && !SDL_GetRectIntersection(&frame_rect, &whole, &rc)) rc = whole;
                    char base[64];
                    base_name(live ? "live" : src.path, base, sizeof base);
                    if (export_start(&exp, base, a, b, source_seq(&src, a), rc, fps)) {
                        paused = true;
                        scrubbing = false;
                    }
                }
                if (k == SDLK_ESCAPE || k == SDLK_Q) quit = true;
                if (k == SDLK_SPACE) {
                    if (live) {
                        paused = !paused;
                    } else {
                        if (paused && idx == n - 1) new_idx = 0;    /* replay from the start */
                        paused = !paused;
                        play_t = source_t_ms(&src, new_idx);
                    }
                }
                if (k == SDLK_RIGHT) { new_idx = idx + step; jumped = true; }
                if (k == SDLK_LEFT)  { new_idx = idx - step; jumped = true; }
                if (k == SDLK_HOME)  { new_idx = 0;          jumped = true; }
                if (k == SDLK_END)   { new_idx = n - 1;      jumped = true; }
                if (k == SDLK_COMMA  && speed_i > 0)            speed_i--;
                if (k == SDLK_PERIOD && speed_i < n_speeds - 1) speed_i++;
                if (k == SDLK_A) {
                    const int steps = n_algos + 1;
                    algo_sel = (algo_sel + ((e.key.mod & SDL_KMOD_SHIFT) ? steps - 1 : 1)) % steps;
                    det_dirty = true;
                }
                if (k == SDLK_D) { detect_on = !detect_on; det_dirty = true; }
                if (k == SDLK_T) keep->tab = TAB_DETECT;
                if (k == SDLK_F || k == SDLK_H) keep->tab = TAB_CAMERA;
                if (k == SDLK_TAB) keep->tab = (keep->tab + ((e.key.mod & SDL_KMOD_SHIFT) ? N_TABS - 1 : 1)) % N_TABS;
                if (k >= SDLK_1 && k < SDLK_1 + N_TABS) keep->tab = (int) (k - SDLK_1);
                if (k == SDLK_O) { menu.open = false; run_menu_open(&keep->menu, RUN_MENU_A, live ? "" : src.path); }
                if (k == SDLK_B && b_allowed) { menu.open = false; run_menu_open(&keep->menu, RUN_MENU_B, keep->b_path); }
                if ((k == SDLK_J || k == SDLK_K) && keep->b_open && b_allowed) {
                    keep->b_shift += (k == SDLK_K ? 1.0f : -1.0f) * ((e.key.mod & SDL_KMOD_SHIFT) ? 100.0f : 10.0f);
                    keep->b_shown_seq = UINT32_MAX;
                }
                if (k == SDLK_E && rerun.algo >= 0 && n > 0) {
                    /* Next (Shift: previous) record where the PC and the robot disagree. */
                    const int dir = (e.key.mod & SDL_KMOD_SHIFT) ? n - 1 : 1;
                    for (int j = 1; j < n; j++) {
                        const int i = (idx + dir * j) % n;
                        if (rerun_disagrees(&rerun, &src, i)) { new_idx = i; jumped = true; break; }
                    }
                }
                if (k == SDLK_R) best = sharp;
                if (k == SDLK_P) {
                    if (live && keep->tab == TAB_CAMERA) cam_save(&cam);
                    else          tune_save(&tune);
                }
                if (k == SDLK_C) keep->tab = TAB_CAMERA;
                if (k == SDLK_Z && n > 1) {
                    view0 = source_t_ms(&src, 0);
                    view1 = source_t_ms(&src, n - 1);
                    if (live && !paused) view0 = view1 - (view1 - view0 > LIVE_SPAN_MS ? view1 - view0 : LIVE_SPAN_MS);
                }
                if (k == SDLK_S && px != NULL) {
                    char base[64], name[128];
                    base_name(live ? "live" : src.path, base, sizeof base);
                    snprintf(name, sizeof name, "%s%s_%05u.pgm", is_dir("images/real") ? "images/real/" : "", base, cur_seq);
                    const img_err_t ie = pgm_write(name, px, src.hdr.width, src.hdr.height);
                    if (ie == IMG_OK) printf("saved %s\n", name);
                    else              fprintf(stderr, "%s: %s\n", name, img_strerror(ie));
                }
                if (k == SDLK_W && n > 0 && !csv_only && ensure_dir("runs")) {
                    /* What the plots show, as a log of its own. */
                    const int a = source_index_at(&src, view0);
                    int b = source_index_at(&src, view1);
                    if (b < a) b = a;
                    char base[64], name[128];
                    base_name(live ? "live" : src.path, base, sizeof base);
                    next_log_name(base, name, sizeof name);
                    const char *algo = live ? (single ? line_algos[algo_sel].name : "") : NULL;
                    const line_params_t *p = live ? (single ? cur : &line_params_default) : NULL;
                    char note[64];
                    snprintf(note, sizeof note, live ? "recorded live by view" : "cut from %s", base);
                    if (source_save(&src, name, a, b, algo, p, note))
                        printf("saved %s (%d frames)\n", name, b - a + 1);
                }
                break;
            }
            default:
                break;
            }
        }
        if (quit) break;

        /* Run B changed: which of its series go with which of A's. */
        if (keep->b_gen != b_gen_seen) {
            b_gen_seen = keep->b_gen;
            n_b_series = keep->b_open ? make_series(&keep->b, b_series) : 0;
            for (int k = 0; k < n_series; k++) b_match[k] = match_series(&series[k], b_series, n_b_series);
            keep->b_shown_seq = UINT32_MAX;
        }

        /* The events may have changed the algorithm. */
        single = algo_sel < n_algos;
        tune_select(&tune, single ? algo_sel : -1);
        cur = single ? tune_params(&tune, algo_sel) : NULL;

        /* ---------- live: take in a new frame ---------- */
        if (live) {
            bool got = false;
            SDL_LockMutex(shared.lock);
            if (shared.fresh) {
                frame_t tmp = incoming;
                incoming = shared.latest;
                shared.latest = tmp;
                shared.fresh = false;
                got = true;
            }
            memcpy(status, shared.status, sizeof status);
            /* Camera control: hand over the panel's writes, take the registers read back. */
            shared.cam_on = keep->tab == TAB_CAMERA;
            for (int i = 0; i < cam.n_ops; i++) {
                int j = 0;
                while (j < shared.n_cam_ops && shared.cam_ops[j].reg != cam.ops[i].reg) j++;
                if (j < CAM_MAX_OPS) {
                    shared.cam_ops[j] = cam.ops[i];
                    if (j == shared.n_cam_ops) shared.n_cam_ops++;
                }
                shared.cam_reg[cam.ops[i].reg] = cam.ops[i].val;
            }
            cam.n_ops = 0;
            memcpy(cam.reg, shared.cam_reg, sizeof cam.reg);
            memcpy(cam.have, shared.cam_have, sizeof cam.have);
            memcpy(cam_err, shared.cam_err, sizeof cam_err);
            SDL_UnlockMutex(shared.lock);

            if (got) {
                frames_this_second++;
                const uint32_t now_us = (uint32_t) (SDL_GetTicksNS() / 1000u);
                if (!paused) {
                    /* Record it as the robot would: PC detection, timing, sharpness. */
                    runlog_record_t rec;
                    memset(&rec, 0, sizeof rec);
                    rec.t_us     = now_us;
                    rec.frame_no = src.next_seq;
                    rec.loop_us  = last_us ? now_us - last_us : 0;
                    rec.flags    = RUNLOG_F_PIXELS;
                    if (detect_on && single) {
                        ui_detection_t d;
                        ui_run_detection(&line_algos[algo_sel], incoming.pixels, incoming.w, incoming.h, cur, &d);
                        runlog_set_detection(&rec, &d.res, &d.dbg);
                        rec.detect_us = (uint32_t) d.us;
                    }
                    rec.channel[0] = sharpness(incoming.pixels, incoming.w, incoming.h);
                    if (!source_push(&src, incoming.pixels, incoming.w, incoming.h, &rec)) break;
                    n = source_count(&src);
                    new_idx = n - 1;
                }
                last_us = now_us;
            }
            const uint64_t now = SDL_GetTicks();
            if (now - fps_t0 >= 1000) {
                fps = (float) frames_this_second * 1000.0f / (float) (now - fps_t0);
                frames_this_second = 0;
                fps_t0 = now;
            }
        }

        /* ---------- position ---------- */
        if (scrubbing && n > 0) {
            float mx, my;
            ui_mouse(ren, &mx, &my);
            const float t0 = source_t_ms(&src, 0), t1 = source_t_ms(&src, n - 1);
            const float t = my < timeline.y + timeline.h + 2
                ? t0 + (t1 - t0) * (mx - timeline.x) / timeline.w
                : view0 + (view1 - view0) * (mx - plots.x) / plots.w;
            new_idx = source_index_at(&src, t);
            jumped = true;
        }
        if (jumped) paused = true;      /* live: looking back freezes the buffer; log: stops playback */

        const uint64_t now = SDL_GetTicks();
        if (!live && !paused && n > 0) {
            play_t += (float) (now - last_tick) * speeds[speed_i];
            new_idx = source_index_at(&src, play_t);
            if (play_t >= source_t_ms(&src, n - 1)) { paused = true; new_idx = n - 1; }
        }
        last_tick = now;

        if (n > 0) {
            if (new_idx < 0) new_idx = 0;
            if (new_idx > n - 1) new_idx = n - 1;
            idx = new_idx;
            cur_seq = source_seq(&src, idx);
        }

        /* Plot window: follow "now" live, keep the cursor in view otherwise. */
        if (n > 0) {
            const float t_lo = source_t_ms(&src, 0), t_hi = source_t_ms(&src, n - 1);
            if (!view_set) { view0 = t_lo; view1 = t_hi > t_lo ? t_hi : t_lo + 1; view_set = true; }
            const float span = view1 - view0;
            const float tc = source_t_ms(&src, idx);
            if (live && !paused) {
                view1 = t_hi;
                view0 = t_hi - span;
            } else if (tc < view0 || tc > view1) {
                view0 = tc - (tc > view1 ? 0.9f : 0.1f) * span;
                if (view0 + span > t_hi) view0 = t_hi - span;
                if (view0 < t_lo) view0 = t_lo;
                view1 = view0 + span;
            }
        }

        /* Exporting: one record per drawn frame. */
        if (exp.on && n > 0) {
            paused = true;
            idx = SDL_min(exp.cur, n - 1);
            cur_seq = source_seq(&src, idx);
        }

        /* ---------- the shown frame ---------- */
        if (n > 0 && cur_seq != shown_seq) {
            px = source_pixels(&src, idx);
            if (px != NULL) {
                if (!ui_image_update(ren, &image, px, src.hdr.width, src.hdr.height)) break;
                sharp = sharpness(px, src.hdr.width, src.hdr.height);
                histo_make(&histo, px, src.hdr.width, src.hdr.height);
                if (sharp > best) best = sharp;
            }
            shown_seq = cur_seq;
            det_dirty = true;
        }
        if (det_dirty) {
            memset(det, 0, sizeof det);
            if (detect_on && px != NULL)
                for (int a = 0; a < n_algos; a++)
                    if (!single || a == algo_sel)
                        ui_run_detection(&line_algos[a], px, src.hdr.width, src.hdr.height, tune_params(&tune, a), &det[a]);
            det_dirty = false;
        }

        /* The whole run with the same algorithm and knobs, a few ms per frame. */
        if (!live && !csv_only) {
            const bool on = detect_on && single && src.hdr.pixel_bytes > 0;
            rerun_set(&rerun, &src, on ? algo_sel : -1, cur);
            rerun_step(&rerun, &src, 4000000u);
        }

        /* Run B at the same time from its start (plus the shift). */
        const bool b_on = b_allowed && keep->b_open;     /* B is kept while A is live, but not shown */
        const int b_idx = b_on && n > 0 ? b_index_at(keep, source_t_ms(&src, idx)) : -1;
        bool b_px = false;
        if (b_idx >= 0) {
            const uint32_t bseq = source_seq(&keep->b, b_idx);
            if (bseq != keep->b_shown_seq) {
                const uint8_t *p = source_pixels(&keep->b, b_idx);
                if (p != NULL && !ui_image_update(ren, b_image, p, keep->b.hdr.width, keep->b.hdr.height)) break;
                keep->b_shown_seq = p != NULL ? bseq : UINT32_MAX - 1;
            }
            b_px = keep->b_shown_seq == bseq && b_image->tex != NULL;
        }
        line_result_t b_res = {0};
        line_debug_t  b_dbg = {0};
        if (b_idx >= 0) runlog_get_detection(source_rec(&keep->b, b_idx), &b_res, &b_dbg);

        const runlog_record_t *rec = n > 0 ? source_rec(&src, idx) : NULL;
        line_result_t robot_res = {0};
        line_debug_t  robot_dbg = {0};
        if (!live && rec != NULL) runlog_get_detection(rec, &robot_res, &robot_dbg);

        /* ---------- layout ---------- */
        int ow, oh;
        SDL_GetRenderOutputSize(ren, &ow, &oh);
        const float sb_x   = (float) ow - SIDEBAR_W;
        const float img_hh = csv_only ? 0.0f : SDL_max(160.0f, (float) oh * 0.52f);    /* no frames: all plots */
        const bool split = b_on && keep->b.hdr.pixel_bytes > 0;    /* A left, B right */
        const SDL_FRect img_area = { 0, 0, split ? sb_x / 2 : sb_x, img_hh };
        SDL_FRect shot = {0};               /* the pictures drawn (A and B), for V */
        timeline = (SDL_FRect){ UI_PAD + LABEL_W, img_hh + 10, sb_x - 2 * UI_PAD - LABEL_W, TIMELINE_H };
        const float plots_y = timeline.y + timeline.h + 10;
        const float plots_h = (float) oh - plots_y - UI_LINE_H - 8;
        const int   rows    = SDL_max(1, (int) ((plots_h + PLOT_GAP) / (PLOT_H + PLOT_GAP)));
        const float plot_h  = n_series > 0 && n_series <= rows
            ? SDL_min(PLOT_H_MAX, (plots_h + PLOT_GAP) / (float) n_series - PLOT_GAP) : PLOT_H;
        if (plot_first > n_series - rows) plot_first = n_series - rows;
        if (plot_first < 0) plot_first = 0;
        const int   shown   = SDL_min(rows, n_series - plot_first);
        plots  = (SDL_FRect){ timeline.x, plots_y, timeline.w, (float) shown * (plot_h + PLOT_GAP) };
        labels = (SDL_FRect){ UI_PAD, plots_y, LABEL_W, plots.h };

        ui_fill(ren, (SDL_FRect){ 0, 0, (float) ow, (float) oh }, UI_DESK);

        /* ---------- frame ---------- */
        const int W = src.hdr.width, H = src.hdr.height;
        if (px != NULL && image.tex) {
            const SDL_FRect dst = ui_fit_rect(W, H, (SDL_FRect){ img_area.x + 8, img_area.y + 8, img_area.w - 16, img_area.h - 8 });
            SDL_RenderTexture(ren, image.tex, NULL, &dst);
            shot = dst;
            ui_frame(ren, (SDL_FRect){ dst.x - 1, dst.y - 1, dst.w + 2, dst.h + 2 }, UI_LINE);
            ui_draw_ref_row(ren, dst, W, H, single ? cur : robot_params);
            if (detect_on) {
                if (!single) {
                    for (int a = 0; a < n_algos; a++)
                        ui_draw_detection(ren, dst, W, H, tune_params(&tune, a), &det[a].res, &det[a].dbg,
                                          ui_algo_color(a), false);
                } else {
                    ui_draw_detection(ren, dst, W, H, cur, &det[algo_sel].res, &det[algo_sel].dbg,
                                      live ? UI_ORANGE : UI_TEAL, live);
                }
            }
            if (!live) ui_draw_detection(ren, dst, W, H, robot_params, &robot_res, &robot_dbg, UI_ORANGE, true);
            if (exp.on) {                       /* which moment, burnt into the video */
                char base[64], stamp[128];
                base_name(live ? "live" : src.path, base, sizeof base);
                snprintf(stamp, sizeof stamp, "%s  %.3f s  #%d", base, (double) source_t_ms(&src, idx) / 1000.0, idx + 1);
                const float sw = ui_text_width(stamp) + 12;
                ui_fill(ren, (SDL_FRect){ dst.x, dst.y + dst.h - UI_LINE_H - 4, sw, UI_LINE_H + 4 }, UI_SURFACE);
                ui_text(ren, dst.x + 6, dst.y + dst.h - UI_LINE_H - 2, UI_TEXT, stamp);
            }
            if (split) {
                ui_fill(ren, (SDL_FRect){ dst.x, dst.y, ui_text_width("A") + 12, UI_LINE_H + 4 }, UI_SURFACE);
                ui_text(ren, dst.x + 6, dst.y + 2, UI_TEXT, "A");
            }
        } else if (!csv_only) {
            ui_text(ren, UI_PAD + 8, UI_PAD + 8, UI_FAINT, n == 0 ? "no image yet" : "no pixels logged for this frame");
        }
        if (split) {
            const runlog_header_t *bh = &keep->b.hdr;
            const SDL_FRect b_area = { img_area.w, 0, img_area.w, img_hh };
            const SDL_FRect dst = ui_fit_rect(bh->width, bh->height, (SDL_FRect){ b_area.x + 8, b_area.y + 8, b_area.w - 16, b_area.h - 8 });
            if (b_px) {
                SDL_RenderTexture(ren, b_image->tex, NULL, &dst);
                const line_params_t *bp = bh->params_bytes == sizeof(line_params_t) ? &bh->params : &line_params_default;
                ui_draw_ref_row(ren, dst, bh->width, bh->height, bp);
                ui_draw_detection(ren, dst, bh->width, bh->height, bp, &b_res, &b_dbg, UI_ORANGE, true);
            } else {
                ui_fill(ren, dst, UI_SURFACE_LOW);
                ui_text(ren, dst.x + 8, dst.y + UI_LINE_H + 12, UI_FAINT, b_idx < 0 ? "B has no frame at this time" : "no pixels logged for this frame");
            }
            ui_frame(ren, (SDL_FRect){ dst.x - 1, dst.y - 1, dst.w + 2, dst.h + 2 }, B_COLOR);
            if (shot.w > 0) SDL_GetRectUnionFloat(&shot, &dst, &shot);
            else            shot = dst;
            ui_fill(ren, (SDL_FRect){ dst.x, dst.y, ui_text_width("B") + 12, UI_LINE_H + 4 }, UI_SURFACE);
            ui_text(ren, dst.x + 6, dst.y + 2, B_COLOR, "B");
        }

        if (shot.w > 0) frame_rect = (SDL_Rect){ (int) shot.x - 4, (int) shot.y - 4, (int) shot.w + 8, (int) shot.h + 8 };
        else            frame_rect = (SDL_Rect){ 0, 0, (int) sb_x, (int) img_hh };

        /* ---------- timeline: whole buffer, lost line red, dropped frames amber ---------- */
        ui_fill(ren, timeline, UI_RAISED);
        if (n > 0) {
            const float t0 = source_t_ms(&src, 0), t1 = source_t_ms(&src, n - 1);
            const float tspan = t1 > t0 ? t1 - t0 : 1;
            for (int i = 0; i < n; i++) {
                const runlog_record_t *r = source_rec(&src, i);
                const float x = timeline.x + timeline.w * (source_t_ms(&src, i) - t0) / tspan;
                if (!csv_only && detect_on && (live ? single : true) && !(r->flags & RUNLOG_F_FOUND))
                    ui_fill(ren, (SDL_FRect){ x, timeline.y, 2, timeline.h }, UI_RED);
                if (rerun_disagrees(&rerun, &src, i))
                    ui_fill(ren, (SDL_FRect){ x, timeline.y + timeline.h / 2, 2, timeline.h / 2 }, UI_TEAL);
                if (i > 0 && r->dropped != source_rec(&src, i - 1)->dropped)
                    ui_fill(ren, (SDL_FRect){ x - 1, timeline.y, 3, timeline.h / 2 }, UI_AMBER);
            }
            const float a = timeline.x + timeline.w * (view0 - t0) / tspan;
            const float b = timeline.x + timeline.w * (view1 - t0) / tspan;
            ui_frame(ren, (SDL_FRect){ SDL_max(a, timeline.x), timeline.y - 2,
                                       SDL_max(2.0f, SDL_min(b, timeline.x + timeline.w) - SDL_max(a, timeline.x)),
                                       timeline.h + 4 }, UI_MUTED);
            const float cx = timeline.x + timeline.w * (source_t_ms(&src, idx) - t0) / tspan;
            ui_fill(ren, (SDL_FRect){ cx - 1, timeline.y - 3, 3, timeline.h + 6 }, UI_TEXT);
        }
        if (live) snprintf(line, sizeof line, "%s", paused ? "paused" : "live");
        else      snprintf(line, sizeof line, "%s %.2fx", paused ? "paused" : "playing", (double) speeds[speed_i]);
        ui_text(ren, UI_PAD, timeline.y + (timeline.h - UI_LINE_H) / 2, paused ? UI_MUTED : UI_GREEN, line);

        /* ---------- plots ---------- */
        char val[32];
        const series_t pc_offset = { .name = "pc offset px", .color = UI_TEAL, .kind = SERIES_PC, .index = PC_OFFSET };
        for (int s = 0; s < shown && n > 0; s++) {
            const int k = plot_first + s;
            const float py = plots_y + (float) s * (plot_h + PLOT_GAP);
            const SDL_FRect area = { plots.x, py, plots.w, plot_h };
            float lo, hi;
            const bool with_pc = series[k].kind == SERIES_FIXED && series[k].index == S_OFFSET && rerun.algo >= 0;
            const int  bk = b_on ? b_match[k] : -1;
            layer_t ly[3];
            int n_ly = 0;
            ly[n_ly++] = (layer_t){ samples_of(&src, &series[k]), series[k].color };
            if (with_pc) ly[n_ly++] = (layer_t){ samples_of(&src, &pc_offset), UI_TEAL };
            if (bk >= 0) {
                ly[n_ly] = (layer_t){ samples_of(&keep->b, &b_series[bk]), B_COLOR };
                ly[n_ly++].s.shift = keep->b_shift;
            }
            draw_plot(ren, ly, n_ly, area, view0, view1, &lo, &hi);

            const bool pc_idle = series[k].kind == SERIES_PC && rerun.algo < 0;
            float name_w = LABEL_W - 12;
            if (bk >= 0) {                      /* B's value top right, the name cut to fit */
                format_value(val, sizeof val, b_idx >= 0 ? value_at(&keep->b, &b_series[bk], b_idx) : NAN);
                ui_text_right(ren, UI_PAD + LABEL_W - 12, py + 2, B_COLOR, val);
                name_w -= ui_text_width(val) + 8;
            }
            snprintf(line, sizeof line, "%.*s", SDL_max(1, (int) (name_w / UI_CHAR_W)), series[k].name);
            ui_text(ren, UI_PAD, py + 2, pc_idle ? UI_FAINT : series[k].color, line);
            format_value(val, sizeof val, value_at(&src, &series[k], idx));
            ui_text_right(ren, UI_PAD + LABEL_W - 12, py + plot_h - UI_LINE_H, UI_TEXT, val);
            if (with_pc) {
                format_value(val, sizeof val, series_value(&src, idx, &pc_offset));
                snprintf(line, sizeof line, "pc %s", val);
                ui_text(ren, UI_PAD, py + plot_h - UI_LINE_H, UI_TEAL, line);
            }
            format_value(val, sizeof val, hi);
            ui_text(ren, area.x + 4, py + 1, UI_FAINT, val);
            format_value(val, sizeof val, lo);
            ui_text(ren, area.x + 4, py + plot_h - UI_LINE_H, UI_FAINT, val);
        }
        if (n > 0 && shown > 0) {
            const float tc = source_t_ms(&src, idx);
            if (tc >= view0 && tc <= view1) {
                const float cx = plots.x + plots.w * (tc - view0) / (view1 - view0);
                ui_line(ren, cx, plots_y, cx, plots_y + plots.h - PLOT_GAP, UI_TEXT);
            }
            /* live: seconds back from the newest frame; log: ms from the start */
            const float t_new = source_t_ms(&src, n - 1);
            if (live) snprintf(line, sizeof line, "%.1f s", (double) (view0 - t_new) / 1000.0);
            else if (src.time_is_rows) snprintf(line, sizeof line, "row %.0f", (double) view0);
            else      snprintf(line, sizeof line, "%.0f ms", (double) view0);
            ui_text(ren, plots.x, plots_y + plots.h, UI_FAINT, line);
            if (live && view1 >= t_new) snprintf(line, sizeof line, "now");
            else if (live)              snprintf(line, sizeof line, "%.1f s", (double) (view1 - t_new) / 1000.0);
            else if (src.time_is_rows)  snprintf(line, sizeof line, "row %.0f", (double) view1);
            else                        snprintf(line, sizeof line, "%.0f ms", (double) view1);
            ui_text_right(ren, plots.x + plots.w, plots_y + plots.h, UI_FAINT, line);
            if (n_series > shown) {
                snprintf(line, sizeof line, "%d-%d of %d", plot_first + 1, plot_first + shown, n_series);
                ui_text(ren, UI_PAD, plots_y + plots.h, UI_FAINT, line);
            }
        }

        /* ---------- sidebar ---------- */
        ui_fill(ren, (SDL_FRect){ sb_x, 0, SIDEBAR_W, (float) oh }, UI_SURFACE);
        ui_line(ren, sb_x, 0, sb_x, (float) oh, UI_LINE);
        const float x  = sb_x + UI_PAD;
        const float xr = (float) ow - UI_PAD;
        const int   max_chars = (int) ((xr - x) / UI_CHAR_W);

        /* The beige bar, as on the desktop. */
        const float bar_h = UI_LINE_H + 10;
        ui_fill(ren, (SDL_FRect){ sb_x, 0, SIDEBAR_W, bar_h }, UI_BAR);
        ui_title(ren, x, 5, UI_BAR_TEXT, "DRAGSTER");
        ui_title(ren, x + ui_title_width("DRAGSTER") + 10, 5, UI_BAR_MUTED, live ? "LIVE" : "LOG");
        if (live) snprintf(line, sizeof line, "%s  %.0f fps", paused ? "PAUSED" : "REC", (double) fps);
        else      snprintf(line, sizeof line, "%s", paused ? "PAUSED" : "PLAYING");
        ui_text_right(ren, xr, 5, UI_BAR_TEXT, line);
        float y = bar_h + 10;

        /* ---------- always shown: the runs and where we are ---------- */
        if (live) {
            snprintf(line, sizeof line, "live  %s", arg);
            y = run_menu_draw_box(&keep->menu.box_a, ren, x, xr, y + 4, "A", line, UI_TEXT, NULL,
                                  keep->menu.open && keep->menu.for_ == RUN_MENU_A);
            keep->menu.box_b = (SDL_FRect){0};
            const bool streaming = strncmp(status, "streaming", 9) == 0;
            snprintf(line, sizeof line, "%.*s", max_chars, status);
            ui_text(ren, x, y, streaming ? UI_TEXT : UI_RED, line);              y += UI_LINE_H;
        } else {
            char base[64];
            base_name(src.path, base, sizeof base);
            y = run_menu_draw_box(&keep->menu.box_a, ren, x, xr, y + 4, "A", base, UI_TEXT, NULL,
                                  keep->menu.open && keep->menu.for_ == RUN_MENU_A);
            if (b_allowed) {
                char bb[64] = "none  (B to compare)";
                if (keep->b_open) base_name(keep->b_path, bb, sizeof bb);
                snprintf(line, sizeof line, "%+.0f ms", (double) keep->b_shift);   /* J / K */
                y = run_menu_draw_box(&keep->menu.box_b, ren, x, xr, y, "B", bb, keep->b_open ? B_COLOR : UI_FAINT,
                                      keep->b_open ? line : NULL, keep->menu.open && keep->menu.for_ == RUN_MENU_B);
            } else {
                keep->menu.box_b = (SDL_FRect){0};
            }
        }
        if (rec != NULL) {
            if (src.time_is_rows) snprintf(line, sizeof line, "%d / %d", idx + 1, n);
            else snprintf(line, sizeof line, "%d / %d   %.1f ms", idx + 1, n, (double) source_t_ms(&src, idx));
            ui_row_kv(ren, x, xr, y, csv_only ? "row" : "record", UI_TEXT, line); y += UI_LINE_H;
        }
        y += 4;

        /* ---------- tabs ---------- */
        static const char *const tab_name[N_TABS] = { "DETECT", "CAMERA", "RUN", "KEYS" };
        {
            const float tw = (xr - x + 12) / (float) N_TABS;
            const float th = UI_LINE_H + 8;
            ui_line(ren, sb_x, y + th, (float) ow, y + th, UI_LINE);
            for (int t = 0; t < N_TABS; t++) {
                const SDL_FRect r = { x - 6 + tw * (float) t, y, tw, th };
                tab_rect[t] = r;
                const bool on = keep->tab == t;
                if (on) {
                    ui_fill(ren, (SDL_FRect){ r.x, r.y, r.w, r.h + 1 }, UI_RAISED);
                    ui_fill(ren, (SDL_FRect){ r.x, r.y, r.w, 2 }, UI_AMBER);
                }
                snprintf(line, sizeof line, "%d %s", t + 1, tab_name[t]);
                const float lw = ui_title_width(line);
                ui_title(ren, r.x + (r.w - lw) / 2, r.y + 5, on ? UI_AMBER : UI_FAINT, line);
            }
            y += th + 10;
        }
        const float bottom = (float) oh - UI_PAD;
        const bool tab_detect = keep->tab == TAB_DETECT, tab_camera = keep->tab == TAB_CAMERA;
        if (!tab_detect) menu.box = (SDL_FRect){0};     /* not drawn: no clicks there */
        if (!tab_camera) cam.drawn = false;

        if (tab_detect && csv_only) {
            ui_text(ren, x, y, UI_FAINT, "no frames: only metrics in this run");   y += UI_LINE_H;
        } else if (tab_detect) {
            y = algo_menu_draw_box(&menu, ren, x, xr, y, algo_sel, live ? UI_ORANGE : UI_TEAL);
            if (!detect_on) {
                ui_text(ren, x, y, UI_FAINT, "off  (D to switch on)");              y += UI_LINE_H;
            } else if (!single) {
                ui_text(ren, x, y, UI_FAINT, "              offset    head");      y += UI_LINE_H;
                for (int a = 0; a < n_algos; a++) {
                    const line_result_t *res = &det[a].res;
                    char off[16] = "-", hd[16] = "-";
                    if (res->found) snprintf(off, sizeof off, "%+.1f", (double) res->offset_px);
                    if (res->found && !isnan(res->heading_deg)) snprintf(hd, sizeof hd, "%+.1f", (double) res->heading_deg);
                    snprintf(line, sizeof line, "%-11s %8s %7s", line_algos[a].name, off, hd);
                    ui_text(ren, x, y, res->found ? ui_algo_color(a) : UI_FAINT, line); y += UI_LINE_H;
                }
            } else if (px != NULL) {
                const ui_detection_t *d = &det[algo_sel];
                ui_text(ren, x, y, live ? UI_ORANGE : UI_TEAL, live ? "line" : "pc");
                const float rx = x + ui_text_width("robot  ");
                if (!d->res.found) {
                    ui_text(ren, rx, y, UI_RED, "no line found");
                } else {
                    format_result(line, sizeof line, &d->res);
                    ui_text(ren, rx, y, UI_TEXT, line);
                }
                snprintf(line, sizeof line, "%.0f us", d->us);
                ui_text_right(ren, xr, y, UI_FAINT, line);
                y += UI_LINE_H;
                if (!live) {
                    ui_text(ren, x, y, UI_ORANGE, "robot");
                    if (!robot_res.found) ui_text(ren, rx, y, UI_RED, "no line found");
                    else {
                        format_result(line, sizeof line, &robot_res);
                        ui_text(ren, rx, y, UI_TEXT, line);
                    }
                    if (d->res.found && robot_res.found) {
                        const float d_off = d->res.offset_px - robot_res.offset_px;
                        const float d_hd  = d->res.heading_deg - robot_res.heading_deg;
                        const bool same = fabsf(d_off) < 0.05f && (fabsf(d_hd) < 0.05f || isnan(d_hd));
                        snprintf(line, sizeof line, "%+.2f", (double) d_off);
                        ui_text_right(ren, xr, y, same ? UI_GREEN : UI_AMBER, same ? "same" : line);
                    }
                    y += UI_LINE_H;
                }
            }
            if (rerun.algo >= 0 && rerun.n > 0) {
                /* The whole run (E jumps to where they disagree). */
                const rerun_t *rr = &rerun;
                if (rr->done < rr->n) snprintf(line, sizeof line, "%d / %d  %.0f%%", rr->done, rr->n,
                                               100.0 * rr->done / rr->n);
                else                  snprintf(line, sizeof line, "%d differ  max %.2f px", rr->disagree, (double) rr->max_abs);
                ui_row_kv(ren, x, xr, y, "whole run", rr->done < rr->n ? UI_MUTED : rr->disagree ? UI_AMBER : UI_GREEN, line);
                y += UI_LINE_H;
                char lost[64];
                snprintf(lost, sizeof lost, "  lost  robot %d  pc %d", rr->robot_lost, rr->pc_lost);
                if (rr->both > 0) snprintf(line, sizeof line, "avg %.2f px", rr->sum_abs / rr->both);
                else              snprintf(line, sizeof line, "-");
                ui_row_kv(ren, x, xr, y, lost, UI_TEXT, line);                  y += UI_LINE_H;
            }
            y += 6;
            if (single) {
                y = ui_heading(ren, x, xr, y, "TUNING");
                tune_draw(&tune, ren, x, xr, y, (int) ((bottom - UI_LINE_H - y) / UI_LINE_H));
                ui_text(ren, x, bottom - UI_LINE_H, UI_FAINT, "Up/Down knob  - + change  X reset  P save");
            }
        }
        if (!tab_detect || csv_only || !single) tune_draw(&tune, ren, x, xr, y, 0);   /* no rows: clears the mouse areas */

        if (tab_camera) {
            if (px != NULL) {
                y = ui_heading(ren, x, xr, y, "FOCUS");
                format_value(val, sizeof val, sharp);
                ui_row_kv(ren, x, xr, y, "sharpness  (R reset best)", UI_TEXT, val); y += UI_LINE_H;
                const SDL_FRect bar = { x, y + 2, xr - x, 8 };
                ui_fill(ren, bar, UI_RAISED);
                if (best > 0) {
                    const float ratio = sharp / best;
                    ui_fill(ren, (SDL_FRect){ bar.x, bar.y, bar.w * ratio, bar.h }, ratio > 0.97f ? UI_GREEN : UI_AMBER);
                }
                y += 22;
            }
            if (px != NULL && histo.total > 0) {
                y = ui_heading(ren, x, xr, y, "HISTOGRAM");
                int thr = -1;                       /* the threshold knob, if the algorithm uses it */
                if (single)
                    for (int kb = 0; kb < line_knob_count; kb++)
                        if (strcmp(line_knobs[kb].name, "threshold") == 0 && line_knob_used_by(&line_knobs[kb], line_algos[algo_sel].name))
                            thr = (int) line_knob_get(cur, &line_knobs[kb]);
                histo_draw(ren, &histo, (SDL_FRect){ x, y + 2, xr - x, 70 }, thr);
                y += 76;
                float tx = x;
                snprintf(line, sizeof line, "%d", histo.otsu);
                ui_text(ren, tx, y, UI_CYAN, "otsu");
                tx += ui_text_width("otsu ");
                ui_text(ren, tx, y, UI_TEXT, line);
                tx += ui_text_width("000  ");
                if (thr >= 0) {
                    snprintf(line, sizeof line, "%d", thr);
                    ui_text(ren, tx, y, UI_AMBER, "thr");
                    ui_text(ren, tx + ui_text_width("thr "), y, UI_TEXT, line);
                }
                snprintf(line, sizeof line, "%d..%d avg %.0f", histo.min, histo.max, (double) histo.mean);
                ui_text_right(ren, xr, y, UI_TEXT, line);
                y += UI_LINE_H;
                snprintf(line, sizeof line, "%.1f%%", 100.0 * (double) histo.sat);
                ui_row_kv(ren, x, xr, y, "clipped (0 or 255)", histo.sat > 0.01f ? UI_AMBER : UI_TEXT, line);
                y += UI_LINE_H + 6;
            }
            y = ui_heading(ren, x, xr, y, "CAMERA CONTROL");
            if (!live) {
                ui_text(ren, x, y, UI_FAINT, "live only (O, first entry)"); y += UI_LINE_H;
            } else if (cam_err[0]) {
                snprintf(line, sizeof line, "%.*s", max_chars, cam_err);
                ui_text(ren, x, y, UI_RED, line);                               y += UI_LINE_H;
                ui_text(ren, x, y, UI_FAINT, "reconnect the Teensy to try again"); y += UI_LINE_H;
            } else if (!strncmp(status, "streaming", 9)) {
                y = cam_draw(&cam, ren, x, xr, y);
                ui_text(ren, x, bottom - UI_LINE_H, UI_FAINT, "Up/Down  - + change  Bksp auto  P save");
            } else {
                ui_text(ren, x, y, UI_FAINT, "no camera connected");            y += UI_LINE_H;
            }
        }

        if (keep->tab == TAB_RUN) {
            if (live) {
                y = ui_heading(ren, x, xr, y, "CAMERA");
                snprintf(line, sizeof line, "%d x %d   %.1f fps", W, H, (double) fps);
                ui_row_kv(ren, x, xr, y, "frame", UI_TEXT, n > 0 ? line : "-");      y += UI_LINE_H;
                snprintf(line, sizeof line, "%d frames  %.1f s", n,
                         n > 1 ? (double) (source_t_ms(&src, n - 1) - source_t_ms(&src, 0)) / 1000.0 : 0.0);
                ui_row_kv(ren, x, xr, y, "buffer", UI_TEXT, line);                   y += UI_LINE_H;
            } else {
                y = ui_heading(ren, x, xr, y, "RUN");
                if (src.hdr.note[0]) {
                    snprintf(line, sizeof line, "%.*s", max_chars, src.hdr.note);
                    ui_text(ren, x, y, UI_MUTED, line);                              y += UI_LINE_H;
                }
                const float dur = source_t_ms(&src, n - 1);
                if (src.time_is_rows) snprintf(line, sizeof line, "%d", n);
                else snprintf(line, sizeof line, "%d in %.2f s (%.0f/s)", n, (double) dur / 1000.0,
                              dur > 0 ? (double) (n - 1) * 1000.0 / (double) dur : 0.0);
                ui_row_kv(ren, x, xr, y, csv_only ? "rows" : "frames", UI_TEXT, line); y += UI_LINE_H;
                if (!csv_only) {
                    snprintf(line, sizeof line, "%u", source_dropped(&src));
                    ui_row_kv(ren, x, xr, y, "dropped", source_dropped(&src) ? UI_RED : UI_TEXT, line); y += UI_LINE_H;
                }
                if (src.csv.cols > 0) {
                    char cb[64];
                    base_name(src.csv_path, cb, sizeof cb);
                    snprintf(line, sizeof line, "%d from %s.csv", n_csv_series, cb);
                    ui_row_kv(ren, x, xr, y, "metrics", UI_TEXT, line);              y += UI_LINE_H;
                } else {
                    ui_row_kv(ren, x, xr, y, "metrics", UI_FAINT, "no CSV");         y += UI_LINE_H;
                }
                if (!csv_only) {
                    ui_row_kv(ren, x, xr, y, "robot algorithm", robot_algo < 0 ? UI_RED : UI_ORANGE,
                              src.hdr.algo[0] ? src.hdr.algo : "?");                 y += UI_LINE_H;
                    if (robot_algo < 0) { ui_text_right(ren, xr, y, UI_RED, "not in this build"); y += UI_LINE_H; }
                }
            }
            y += 6;
            if (rec != NULL && !csv_only) {
                y = ui_heading(ren, x, xr, y, "FRAME");
                if (!live) {
                    snprintf(line, sizeof line, "%u  (+%u)", rec->frame_no,
                             idx > 0 ? rec->frame_no - source_rec(&src, idx - 1)->frame_no : 0u);
                    ui_row_kv(ren, x, xr, y, "camera frame", UI_TEXT, line);         y += UI_LINE_H;
                }
                snprintf(line, sizeof line, "%.2f ms", (double) rec->loop_us / 1000.0);
                ui_row_kv(ren, x, xr, y, "loop", UI_TEXT, line);                     y += UI_LINE_H;
                snprintf(line, sizeof line, "%u us", rec->detect_us);
                ui_row_kv(ren, x, xr, y, "detect", UI_TEXT, line);                   y += UI_LINE_H;
                y += 6;
            }
            if (b_on) {
                y = ui_heading(ren, x, xr, y, "RUN B");
                if (keep->b.hdr.note[0]) {
                    snprintf(line, sizeof line, "%.*s", max_chars, keep->b.hdr.note);
                    ui_text(ren, x, y, UI_MUTED, line);                              y += UI_LINE_H;
                }
                const int bn = source_count(&keep->b);
                snprintf(line, sizeof line, "%d in %.2f s", bn, (double) source_t_ms(&keep->b, bn - 1) / 1000.0);
                ui_row_kv(ren, x, xr, y, "frames", UI_TEXT, line);                   y += UI_LINE_H;
                ui_row_kv(ren, x, xr, y, "robot algorithm", B_COLOR, keep->b.hdr.algo[0] ? keep->b.hdr.algo : "?"); y += UI_LINE_H;
                if (b_idx < 0)          ui_row_kv(ren, x, xr, y, "now", UI_FAINT, "-");
                else if (!b_res.found)  ui_row_kv(ren, x, xr, y, "now", UI_RED, "no line found");
                else {
                    format_result(line, sizeof line, &b_res);
                    ui_row_kv(ren, x, xr, y, "now", UI_TEXT, line);
                }
                y += UI_LINE_H;
                snprintf(line, sizeof line, "%+.0f ms  (J K)", (double) keep->b_shift);
                ui_row_kv(ren, x, xr, y, "shift", UI_TEXT, line);                    y += UI_LINE_H;
            }
        }

        if (keep->tab == TAB_KEYS) {
            static const char *const keys[][2] = {
                { "Space",          "play / pause" },
                { "[ ]  or  , .",   "playback speed" },
                { "Left Right",     "frame (Shift: 10)" },
                { "Home End",       "first / last frame" },
                { "Z",              "plots: whole run" },
                { "A  Shift+A",     "next / previous algorithm" },
                { "D",              "detection on / off" },
                { "E  Shift+E",     "next / prev PC-robot diff" },
                { "O",              "open another run (or live)" },
                { "B",              "pick run B to compare" },
                { "J K",            "shift B 10 ms (Shift: 100)" },
                { "S",              "save the frame as PGM" },
                { "W",              "plot window as a log" },
                { "V  Shift+V",     "video: frames / window" },
                { "P",              "save knobs / camera" },
                { "R",              "reset best sharpness" },
                { "Tab  1-4",       "switch tab" },
                { "T  C",           "detect / camera tab" },
                { "Q  Esc",         "quit" },
            };
            const float kx = x + UI_CHAR_W * 14;
            for (int i = 0; i < (int) (sizeof keys / sizeof keys[0]) && y < bottom - UI_LINE_H; i++) {
                ui_text(ren, x, y, UI_AMBER, keys[i][0]);
                ui_text(ren, kx, y, UI_MUTED, keys[i][1]);
                y += UI_LINE_H;
            }
        }

        algo_menu_draw_list(&menu, ren, x, xr, algo_sel);
        run_menu_draw_list(&keep->menu, ren, x, xr, (float) oh - UI_PAD, live ? "" : src.path,
                           keep->b_path, keep->live_port);
        if (exp.on) {
            if (!export_frame(&exp, ren)) exp.failed = true;
            exp.cur++;
            if (exp.failed || exp.cur > exp.last || exp.cur >= n) {
                export_finish(&exp, false);
                SDL_SetWindowTitle(win, title);
            } else {
                char t[320];
                snprintf(t, sizeof t, "view - exporting %d / %d  (Esc stops)", exp.cur - exp.first, exp.last - exp.first + 1);
                SDL_SetWindowTitle(win, t);
            }
        }
        const uint64_t frame_t1 = SDL_GetTicksNS();
        SDL_RenderPresent(ren);
        stats_add(&stats, frame_t1 - frame_t0, SDL_GetTicksNS() - frame_t1);
    }

    return result;
}

int main(int argc, char **argv) {
    if (!SDL_Init(SDL_INIT_VIDEO)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return EXIT_FAILURE;
    }
    defer SDL_Quit();

    SDL_Window *win;
    SDL_Renderer *ren;
    if (!SDL_CreateWindowAndRenderer("view", 1280, 860, SDL_WINDOW_RESIZABLE, &win, &ren)) {
        fprintf(stderr, "SDL_CreateWindowAndRenderer: %s\n", SDL_GetError());
        return EXIT_FAILURE;
    }
    defer SDL_DestroyWindow(win);
    defer SDL_DestroyRenderer(ren);
    SDL_SetRenderVSync(ren, 1);
    SDL_StartTextInput(win);            /* typed characters, for keys behind AltGr ([ ]) */
    SDL_SetRenderDrawBlendMode(ren, SDL_BLENDMODE_BLEND);
    if (!ui_init(ren)) return EXIT_FAILURE;
    defer ui_quit();                    /* before the renderer goes */

    static keep_t keep = { .detect_on = true, .tab = TAB_DETECT,
                           .b_shown_seq = UINT32_MAX };
    defer keep_close(&keep);            /* textures: before ui_quit and the renderer */
    signal(SIGPIPE, SIG_IGN);           /* ffmpeg gone during an export: a write error, not death */
    const char *first = argc > 1 ? argv[1] : "/dev/ttyACM0";
    snprintf(keep.live_port, sizeof keep.live_port, "%s", is_regular_file(first) ? "/dev/ttyACM0" : first);

    /* Picking a run in the window opens it here; if it can't be opened, the
     * one before comes back. */
    static char path[512], prev[512], next[512];
    snprintf(path, sizeof path, "%s", first);
    const char *csv_arg = argc > 2 ? argv[2] : NULL;
    for (;;) {
        next[0] = '\0';
        const int r = session(win, ren, path, csv_arg, &keep, next, sizeof next);
        csv_arg = NULL;
        if (r == 0) return EXIT_SUCCESS;
        if (r < 0) {
            if (prev[0] == '\0') return EXIT_FAILURE;
            snprintf(path, sizeof path, "%s", prev);
            prev[0] = '\0';
            continue;
        }
        snprintf(prev, sizeof prev, "%s", path);
        snprintf(path, sizeof path, "%s", next[0] ? next : keep.live_port);
    }
}
