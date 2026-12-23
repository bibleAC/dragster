#ifndef LINEDET_H
#define LINEDET_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Line detection for the dragster: one straight line, seen by a camera that
 * looks forward and down. Plain C, no malloc, no defer: this file and
 * linedet.c must also compile for the Teensy (arm-none-eabi-gcc).
 *
 * Coordinates are those of the input image: x = column + 0.5,
 * y = row + 0.5 (pixel centres), origin top-left, y grows downwards.
 * If an algorithm works on a downscaled copy, it must scale its results
 * back to input-image pixels.
 */

/* =========================================================================
 * Tuning parameters. Fractions are of the image width (w) or height (h).
 * line_params_default holds the values the bench was tuned with.
 * ====================================================================== */

enum { LINE_POL_AUTO = 0, LINE_POL_DARK = 1, LINE_POL_LIGHT = 2 };

typedef struct {
    /* shared */
    float ref_frac;            /* reference row (where offset is measured), fraction of h  */
    float scan_top_frac;       /* first scanned row, fraction of h                         */
    int   scan_bottom_margin;  /* last scanned row = h - 1 - this                          */
    int   polarity;            /* LINE_POL_AUTO / _DARK (dark line) / _LIGHT (light line)  */

    /* baseline, multirow */
    int   threshold;           /* grey level that separates line from floor                */
    int   rows;                /* rows scanned by multirow, otsu, local, edges             */

    /* otsu */
    float otsu_min_contrast;   /* the two groups must differ by this much, else no line    */
    float otsu_max_frac;       /* rows where "line" covers more than this fraction of w are skipped */

    /* local, robust (peak against the local average) */
    float peak_min_contrast;   /* minimum dip (or bump) below the local average            */
    float peak_radius_frac;    /* local average over +- this fraction of w                 */
    float peak_max_width_frac; /* wider dark areas are not the line                        */
    float peak_cut;            /* the line is everything beyond this fraction of the dip   */

    /* edges */
    float edge_min;            /* minimum strength of each edge                            */
    float edge_min_score;      /* minimum strength of the pair                             */
    int   edge_min_width;      /* line width limits, pixels                                */
    float edge_max_width_frac; /*   ... and fraction of w                                  */
    int   edge_smooth;         /* box smoothing radius before the gradient (0 = none)      */

    /* robust */
    int   robust_rows;         /* rows scanned                                             */
    float robust_sigma;        /* rows further than this many sigmas from the fit are dropped */
    float robust_min_px;       /* ... but the limit is never below this many pixels        */
    int   robust_passes;       /* drop-and-refit rounds                                    */
    int   robust_min_kept;     /* fewer rows left than this: no line                       */

    /* projection */
    float proj_near_top;       /* near band, fraction of h                                 */
    float proj_near_bottom;
    float proj_far_top;        /* far band: from here to proj_near_top                     */
    float proj_min_contrast;
    float proj_max_width_frac;
} line_params_t;

extern const line_params_t line_params_default;

/* Fraction of a size -> pixel index, rounded and clamped to 0..size-1. */
static inline int line_frac_px(float frac, int size){
    int v = (int)(frac * (float)size + 0.5f);
    return v < 0 ? 0 : v > size - 1 ? size - 1 : v;
}

/* Reference row, and its centre as a y coordinate. */
static inline int   line_ref_row(const line_params_t *p, int h) { return line_frac_px(p->ref_frac, h); }
static inline float line_ref_y(const line_params_t *p, int h)   { return (float)line_ref_row(p, h) + 0.5f; }

/* =========================================================================
 * Results
 * ====================================================================== */

typedef struct {
    bool  found;
    float offset_px;    /* line x at the reference row, minus w/2. + = line is right of centre */
    float heading_deg;  /* tilt. + = line leans right going up. NAN if not measured            */
    float confidence;   /* 0..1, free for the algorithm to use; the bench only reports it      */
} line_result_t;

#define LINE_DEBUG_MAX 64

/* Points the algorithm used (e.g. one per scanned row), drawn on the overlay. */
typedef struct {
    float   x[LINE_DEBUG_MAX];
    float   y[LINE_DEBUG_MAX];
    uint8_t n;
} line_debug_t;

/* img: w*h grayscale bytes, row by row. p: tuning parameters.
 * out: always written. dbg: may be NULL (on the Teensy). Returns out->found. */
typedef bool (*line_detect_fn)(const uint8_t *img, int w, int h, const line_params_t *p,
                               line_result_t *out, line_debug_t *dbg);

typedef struct {
    const char     *name;   /* short, no spaces: used in file names */
    line_detect_fn  fn;
} line_algo_t;

/* All algorithms, in linedet.c. The bench and the viewer run every entry. */
extern const line_algo_t line_algos[];
extern const int         line_algo_count;

/* =========================================================================
 * Knob descriptions, so tools (the viewer) can show and change parameters.
 * ====================================================================== */

typedef enum { LINE_KNOB_INT, LINE_KNOB_FLOAT } line_knob_type_t;

typedef struct {
    const char       *name;     /* field name in line_params_t                       */
    const char       *used_by;  /* space-separated algorithm names, or "*" for all   */
    line_knob_type_t  type;
    size_t            offset;   /* offsetof(line_params_t, field)                    */
    float             min, max, step;
} line_knob_t;

extern const line_knob_t line_knobs[];
extern const int         line_knob_count;

/* Is the knob used by the named algorithm? */
bool line_knob_used_by(const line_knob_t *k, const char *algo_name);

/* Read / write a knob's value in a parameter set (ints are converted). */
float line_knob_get(const line_params_t *p, const line_knob_t *k);
void  line_knob_set(line_params_t *p, const line_knob_t *k, float v);   /* clamps to min..max */

/* Helper for algorithms: add a debug point if there is room and dbg != NULL. */
static inline void line_debug_add(line_debug_t *dbg, float x, float y){
    if(dbg != 0 && dbg->n < LINE_DEBUG_MAX){
        dbg->x[dbg->n] = x;
        dbg->y[dbg->n] = y;
        dbg->n++;
    }
}

#ifdef __cplusplus
}
#endif

#endif /* LINEDET_H */
