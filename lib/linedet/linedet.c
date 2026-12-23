#include <math.h>
#include <string.h>
#include "linedet.h"

/*
 * Line detection algorithms. To add one:
 *   1. write   static bool ld_xxx(const uint8_t *img, int w, int h,
 *                                 const line_params_t *p,
 *                                 line_result_t *out, line_debug_t *dbg)
 *   2. add     { "xxx", ld_xxx },   to line_algos[] at the bottom
 *   3. new parameters: a field in line_params_t (linedet.h), its default in
 *      line_params_default and an entry in line_knobs[] (both below)
 *
 * Plain C11, no malloc: also builds for the Teensy. The per-row helpers keep
 * a few float arrays of LD_MAX_W on the stack (~8 KB): give the FreeRTOS task
 * that runs them enough stack.
 */

#define LD_MAX_W  640
#define LD_MAX_ROWS LINE_DEBUG_MAX
#define RAD2DEG   (180.0f / 3.14159265f)

/* =========================================================================
 * Defaults and knob table
 * ====================================================================== */

const line_params_t line_params_default = {
    .ref_frac            = 0.9f,
    .scan_top_frac       = 1.0f / 3.0f,
    .scan_bottom_margin  = 9,
    .polarity            = LINE_POL_AUTO,

    .threshold           = 128,
    .rows                = 8,

    .otsu_min_contrast   = 20.0f,
    .otsu_max_frac       = 1.0f / 3.0f,

    .peak_min_contrast   = 15.0f,
    .peak_radius_frac    = 0.125f,
    .peak_max_width_frac = 0.25f,
    .peak_cut            = 0.5f,

    .edge_min            = 10.0f,
    .edge_min_score      = 40.0f,
    .edge_min_width      = 2,
    .edge_max_width_frac = 0.2f,
    .edge_smooth         = 1,

    .robust_rows         = 16,
    .robust_sigma        = 3.0f,
    .robust_min_px       = 3.0f,
    .robust_passes       = 2,
    .robust_min_kept     = 3,

    .proj_near_top       = 0.55f,
    .proj_near_bottom    = 0.95f,
    .proj_far_top        = 0.25f,
    .proj_min_contrast   = 10.0f,
    .proj_max_width_frac = 1.0f / 3.0f,
};

#define KI(field, used, lo, hi, st) { #field, used, LINE_KNOB_INT,   offsetof(line_params_t, field), lo, hi, st }
#define KF(field, used, lo, hi, st) { #field, used, LINE_KNOB_FLOAT, offsetof(line_params_t, field), lo, hi, st }

const line_knob_t line_knobs[] = {
    KF(ref_frac,            "*",                                 0.30f, 0.98f, 0.01f),
    KF(scan_top_frac,       "multirow otsu local edges robust",  0.00f, 0.90f, 0.01f),
    KI(scan_bottom_margin,  "multirow otsu local edges robust",  0,     100,   1),
    KI(polarity,            "*",                                 0,     2,     1),
    KI(threshold,           "baseline multirow",                 0,     255,   1),
    KI(rows,                "multirow otsu local edges",         2,     LINE_DEBUG_MAX, 1),
    KF(otsu_min_contrast,   "otsu",                              0.0f,  255.0f, 1.0f),
    KF(otsu_max_frac,       "otsu",                              0.02f, 1.0f,  0.01f),
    KF(peak_min_contrast,   "local robust",                      0.0f,  255.0f, 1.0f),
    KF(peak_radius_frac,    "local robust projection",           0.01f, 0.5f,  0.005f),
    KF(peak_max_width_frac, "local robust",                      0.01f, 1.0f,  0.01f),
    KF(peak_cut,            "local robust projection",           0.05f, 0.95f, 0.05f),
    KF(edge_min,            "edges",                             0.0f,  255.0f, 1.0f),
    KF(edge_min_score,      "edges",                             0.0f,  510.0f, 2.0f),
    KI(edge_min_width,      "edges",                             1,     100,   1),
    KF(edge_max_width_frac, "edges",                             0.01f, 1.0f,  0.01f),
    KI(edge_smooth,         "edges",                             0,     8,     1),
    KI(robust_rows,         "robust",                            3,     LINE_DEBUG_MAX, 1),
    KF(robust_sigma,        "robust",                            0.5f,  10.0f, 0.1f),
    KF(robust_min_px,       "robust",                            0.0f,  50.0f, 0.5f),
    KI(robust_passes,       "robust",                            0,     5,     1),
    KI(robust_min_kept,     "robust",                            2,     LINE_DEBUG_MAX, 1),
    KF(proj_near_top,       "projection",                        0.0f,  1.0f,  0.01f),
    KF(proj_near_bottom,    "projection",                        0.0f,  1.0f,  0.01f),
    KF(proj_far_top,        "projection",                        0.0f,  1.0f,  0.01f),
    KF(proj_min_contrast,   "projection",                        0.0f,  255.0f, 1.0f),
    KF(proj_max_width_frac, "projection",                        0.01f, 1.0f,  0.01f),
};

const int line_knob_count = (int)(sizeof(line_knobs) / sizeof(line_knobs[0]));

bool line_knob_used_by(const line_knob_t *k, const char *algo_name){
    if(strcmp(k->used_by, "*") == 0) return true;
    const size_t len = strlen(algo_name);
    const char *s = k->used_by;
    while(*s){
        while(*s == ' ') s++;
        const char *e = s;
        while(*e && *e != ' ') e++;
        if((size_t)(e - s) == len && strncmp(s, algo_name, len) == 0) return true;
        s = e;
    }
    return false;
}

float line_knob_get(const line_params_t *p, const line_knob_t *k){
    const char *base = (const char *)p + k->offset;
    if(k->type == LINE_KNOB_INT){
        int v;
        memcpy(&v, base, sizeof v);
        return (float)v;
    }
    float v;
    memcpy(&v, base, sizeof v);
    return v;
}

void line_knob_set(line_params_t *p, const line_knob_t *k, float v){
    if(v < k->min) v = k->min;
    if(v > k->max) v = k->max;
    char *base = (char *)p + k->offset;
    if(k->type == LINE_KNOB_INT){
        int iv = (int)lroundf(v);
        memcpy(base, &iv, sizeof iv);
    } else {
        memcpy(base, &v, sizeof v);
    }
}

/* =========================================================================
 * Shared helpers
 * ====================================================================== */

/* Fraction of a size -> a length in pixels (truncated). */
static int frac_len(float frac, int size){
    int v = (int)(frac * (float)size);
    return v < 1 ? 1 : v;
}

static bool result_none(line_result_t *out){
    out->found       = false;
    out->offset_px   = 0.0f;
    out->heading_deg = NAN;
    out->confidence  = 0.0f;
    return false;
}

/* Turn a line x = a + b*y into offset at the reference row + heading. */
static bool result_from_line(line_result_t *out, const line_params_t *p,
                             float a, float b, int w, int h, float conf){
    out->found       = true;
    out->offset_px   = a + b * line_ref_y(p, h) - 0.5f * (float)w;
    out->heading_deg = atanf(-b) * RAD2DEG;
    out->confidence  = conf;
    return true;
}

static int clamp_rows(int n){
    return n < 2 ? 2 : n > LD_MAX_ROWS ? LD_MAX_ROWS : n;
}

/* Row i of n, spread evenly from scan_top_frac down to scan_bottom_margin. */
static int scan_row(const line_params_t *p, int h, int i, int n){
    const int top    = line_frac_px(p->scan_top_frac, h);
    int       bottom = h - 1 - p->scan_bottom_margin;
    if(bottom < top) bottom = top;
    return top + (bottom - top) * i / (n - 1);
}

/* Is pixel value v "line" for a fixed threshold? AUTO means dark line. */
static bool is_line_px(const line_params_t *p, uint8_t v){
    return p->polarity == LINE_POL_LIGHT ? v > p->threshold : v < p->threshold;
}

/* Least-squares fit x = a + b*y over the points with use[i] (all if use == NULL). */
static bool fit_line(const float *xs, const float *ys, const bool *use, int n, float *a, float *b){
    float sy = 0.0f, sx = 0.0f, syy = 0.0f, sxy = 0.0f;
    int   m  = 0;
    for(int i = 0; i < n; i++){
        if(use != 0 && !use[i]) continue;
        sy  += ys[i];
        sx  += xs[i];
        syy += ys[i] * ys[i];
        sxy += ys[i] * xs[i];
        m++;
    }
    if(m < 2) return false;
    const float den = (float)m * syy - sy * sy;
    if(fabsf(den) < 1e-6f) return false;
    *b = ((float)m * sxy - sy * sx) / den;
    *a = (sx - *b * sy) / (float)m;
    return true;
}

/* Fit, drop points far from the line, fit again. Returns how many points were kept. */
static int robust_fit(const line_params_t *p, const float *xs, const float *ys, int n,
                      float *a, float *b, bool *use){
    for(int i = 0; i < n; i++) use[i] = true;
    if(!fit_line(xs, ys, use, n, a, b)) return 0;

    for(int pass = 0; pass < p->robust_passes; pass++){
        float res[LD_MAX_ROWS];
        float sorted[LD_MAX_ROWS];
        int   m = 0;
        for(int i = 0; i < n; i++){
            res[i] = fabsf(xs[i] - (*a + *b * ys[i]));
            if(use[i]) sorted[m++] = res[i];
        }
        for(int i = 1; i < m; i++){                      /* insertion sort, m is small */
            float v = sorted[i];
            int   j = i - 1;
            while(j >= 0 && sorted[j] > v){ sorted[j + 1] = sorted[j]; j--; }
            sorted[j + 1] = v;
        }
        const float median = sorted[m / 2];
        float limit = p->robust_sigma * 1.4826f * median;
        if(limit < p->robust_min_px) limit = p->robust_min_px;

        int kept = 0;
        for(int i = 0; i < n; i++){
            use[i] = res[i] <= limit;
            kept += use[i];
        }
        if(kept < 2 || !fit_line(xs, ys, use, n, a, b)) return 0;
    }

    int kept = 0;
    for(int i = 0; i < n; i++) kept += use[i];
    return kept;
}

static void row_to_float(const uint8_t *px, int w, float *v){
    for(int x = 0; x < w; x++) v[x] = (float)px[x];
}

/*
 * Strongest narrow peak or dip in a 1-D profile, relative to its local
 * average (box of +-radius). With polarity AUTO, whichever deviation is
 * larger wins; DARK / LIGHT only look for dips / peaks. The peak is the run
 * of samples beyond `cut` times the extreme; its weighted centre is returned
 * (sub-pixel). Fails if the contrast is below min_contrast or the run is
 * wider than max_run (a shadow or a finish line, not the line).
 */
static bool find_peak(const float *v, int n, int radius, float min_contrast, int max_run,
                      float cut, int polarity, float *centre){
    float pre[LD_MAX_W + 1];
    float d[LD_MAX_W];

    pre[0] = 0.0f;
    for(int i = 0; i < n; i++) pre[i + 1] = pre[i] + v[i];

    float dmin = INFINITY, dmax = -INFINITY;
    int   imin = 0, imax = 0;
    for(int i = 0; i < n; i++){
        int lo = i - radius < 0     ? 0     : i - radius;
        int hi = i + radius > n - 1 ? n - 1 : i + radius;
        float mean = (pre[hi + 1] - pre[lo]) / (float)(hi - lo + 1);
        d[i] = v[i] - mean;
        if(d[i] < dmin){ dmin = d[i]; imin = i; }
        if(d[i] > dmax){ dmax = d[i]; imax = i; }
    }

    bool dark;
    if(polarity == LINE_POL_DARK)       dark = true;
    else if(polarity == LINE_POL_LIGHT) dark = false;
    else                                dark = -dmin >= dmax;

    const float sign = dark ? -1.0f : 1.0f;
    const float ext  = dark ? -dmin : dmax;
    const int   idx  = dark ? imin  : imax;
    if(ext < min_contrast) return false;

    const float lim = cut * ext;
    int l = idx, r = idx;
    while(l > 0     && sign * d[l - 1] > lim) l--;
    while(r < n - 1 && sign * d[r + 1] > lim) r++;
    const int run = r - l + 1;
    if(run < 2 || run > max_run) return false;

    float sw = 0.0f, sx = 0.0f;
    for(int i = l; i <= r; i++){
        float wgt = sign * d[i] - lim;
        sw += wgt;
        sx += wgt * ((float)i + 0.5f);
    }
    if(sw <= 0.0f) return false;
    *centre = sx / sw;
    return true;
}

/*
 * Best edge pair in a row: a falling edge followed by a rising edge (dark
 * line) or the opposite (light line), between min_w and max_w apart.
 * Score = sum of both edge strengths. No threshold on grey levels at all.
 */
static bool edge_pair(const float *v, int n, const line_params_t *p, float *centre, float *score){
    float s[LD_MAX_W], g[LD_MAX_W];
    const int r     = p->edge_smooth;
    const int min_w = p->edge_min_width;
    const int max_w = frac_len(p->edge_max_width_frac, n);
    const bool want_dark  = p->polarity != LINE_POL_LIGHT;
    const bool want_light = p->polarity != LINE_POL_DARK;

    for(int i = 0; i < n; i++){
        if(r == 0 || i < r || i > n - 1 - r){ s[i] = v[i]; continue; }
        float sum = 0.0f;
        for(int k = -r; k <= r; k++) sum += v[i + k];
        s[i] = sum / (float)(2 * r + 1);
    }
    g[0] = g[n - 1] = 0.0f;
    for(int i = 1; i < n - 1; i++) g[i] = s[i + 1] - s[i - 1];

    float best = 0.0f;
    int   bi = -1, bj = -1;
    for(int i = 1; i < n - 1; i++){
        const bool fall = want_dark  && -g[i] >= p->edge_min;
        const bool rise = want_light &&  g[i] >= p->edge_min;
        if(!fall && !rise) continue;
        int jmax = i + max_w < n - 2 ? i + max_w : n - 2;
        for(int j = i + min_w; j <= jmax; j++){
            float sc = 0.0f;
            if(fall && g[j] >= p->edge_min)  sc = -g[i] + g[j];   /* dark line  */
            if(rise && -g[j] >= p->edge_min) sc =  g[i] - g[j];   /* light line */
            if(sc > best){ best = sc; bi = i; bj = j; }
        }
    }
    if(bi < 0) return false;
    *centre = 0.5f * (float)(bi + bj) + 0.5f;
    *score  = best;
    return true;
}

/*
 * Otsu: the threshold that best splits the pixels into two groups
 * (maximum between-class variance). Computed on rows y0..y1, every `step`
 * pixels. Also returns the two group means and sizes.
 */
static int otsu(const uint8_t *img, int w, int y0, int y1, int step, float *mean_lo, float *mean_hi,
                uint32_t *count_lo, uint32_t *count_hi){
    uint32_t hist[256] = {0};
    uint32_t total = 0;
    for(int y = y0; y < y1; y += step)
        for(int x = 0; x < w; x += step){
            hist[img[y * w + x]]++;
            total++;
        }

    double sum_all = 0.0;
    for(int i = 0; i < 256; i++) sum_all += (double)i * hist[i];

    double w0 = 0.0, sum0 = 0.0, best = -1.0;
    int    t = 128;
    for(int i = 0; i < 256; i++){
        w0 += hist[i];
        if(w0 == 0.0) continue;
        double w1 = (double)total - w0;
        if(w1 == 0.0) break;
        sum0 += (double)i * hist[i];
        double m0 = sum0 / w0;
        double m1 = (sum_all - sum0) / w1;
        double v  = w0 * w1 * (m0 - m1) * (m0 - m1);
        if(v > best){
            best = v;
            t = i;
            *mean_lo  = (float)m0;
            *mean_hi  = (float)m1;
            *count_lo = (uint32_t)w0;
            *count_hi = (uint32_t)w1;
        }
    }
    return t;
}

/* =========================================================================
 * baseline: one row, fixed threshold, centre of the line pixels.
 * No heading. The reference to beat.
 * ====================================================================== */

static bool ld_baseline(const uint8_t *img, int w, int h, const line_params_t *p,
                        line_result_t *out, line_debug_t *dbg)
{
    const int row = line_ref_row(p, h);
    const uint8_t *px = img + row * w;

    float sum = 0.0f;
    int   cnt = 0;
    for(int x = 0; x < w; x++){
        if(is_line_px(p, px[x])){
            sum += (float)x + 0.5f;
            cnt++;
        }
    }

    out->found       = cnt >= 2;
    out->offset_px   = out->found ? sum / (float)cnt - 0.5f * (float)w : 0.0f;
    out->heading_deg = NAN;
    out->confidence  = out->found ? 1.0f : 0.0f;

    if(out->found)
        line_debug_add(dbg, sum / (float)cnt, line_ref_y(p, h));
    return out->found;
}

/* =========================================================================
 * multirow: several rows, fixed threshold, centre of the line pixels per
 * row, straight-line fit -> offset + heading.
 * ====================================================================== */

static bool ld_multirow(const uint8_t *img, int w, int h, const line_params_t *p,
                        line_result_t *out, line_debug_t *dbg)
{
    const int rows = clamp_rows(p->rows);
    float xs[LD_MAX_ROWS], ys[LD_MAX_ROWS];
    int   n = 0;

    for(int i = 0; i < rows; i++){
        const int row = scan_row(p, h, i, rows);
        const uint8_t *px = img + row * w;

        float sum = 0.0f;
        int   cnt = 0;
        for(int x = 0; x < w; x++){
            if(is_line_px(p, px[x])){
                sum += (float)x + 0.5f;
                cnt++;
            }
        }
        if(cnt < 2) continue;

        xs[n] = sum / (float)cnt;
        ys[n] = (float)row + 0.5f;
        line_debug_add(dbg, xs[n], ys[n]);
        n++;
    }

    float a, b;
    if(!fit_line(xs, ys, 0, n, &a, &b)) return result_none(out);
    return result_from_line(out, p, a, b, w, h, (float)n / (float)rows);
}

/* =========================================================================
 * otsu: like multirow, but the threshold comes from the frame itself
 * (Otsu on the scanned area). With polarity AUTO the line is the smaller of
 * the two groups. Rows where "line" pixels cover more than otsu_max_frac of
 * the row are skipped (shadow, finish line).
 * ====================================================================== */

static bool ld_otsu(const uint8_t *img, int w, int h, const line_params_t *p,
                    line_result_t *out, line_debug_t *dbg)
{
    float m_lo = 0.0f, m_hi = 0.0f;
    uint32_t c_lo = 0, c_hi = 0;
    const int t = otsu(img, w, line_frac_px(p->scan_top_frac, h), h, 2, &m_lo, &m_hi, &c_lo, &c_hi);
    if(m_hi - m_lo < p->otsu_min_contrast) return result_none(out);   /* flat frame: no line */

    bool dark_line;
    if(p->polarity == LINE_POL_DARK)       dark_line = true;
    else if(p->polarity == LINE_POL_LIGHT) dark_line = false;
    else                                   dark_line = c_lo < c_hi;

    const int rows    = clamp_rows(p->rows);
    const int max_cnt = frac_len(p->otsu_max_frac, w);
    float xs[LD_MAX_ROWS], ys[LD_MAX_ROWS];
    int   n = 0;

    for(int i = 0; i < rows; i++){
        const int row = scan_row(p, h, i, rows);
        const uint8_t *px = img + row * w;

        float sum = 0.0f;
        int   cnt = 0;
        for(int x = 0; x < w; x++){
            bool is_line = dark_line ? px[x] <= t : px[x] > t;
            if(is_line){
                sum += (float)x + 0.5f;
                cnt++;
            }
        }
        if(cnt < 2 || cnt > max_cnt) continue;

        xs[n] = sum / (float)cnt;
        ys[n] = (float)row + 0.5f;
        line_debug_add(dbg, xs[n], ys[n]);
        n++;
    }

    float a, b;
    if(!fit_line(xs, ys, 0, n, &a, &b)) return result_none(out);
    return result_from_line(out, p, a, b, w, h, (float)n / (float)rows);
}

/* =========================================================================
 * local: per row, compare each pixel with the average of its neighbourhood
 * and take the strongest narrow dip (or peak). Brightness changes slower
 * than the line (gradient, shadow) cancel out; wide dark areas are rejected.
 * ====================================================================== */

static bool ld_local(const uint8_t *img, int w, int h, const line_params_t *p,
                     line_result_t *out, line_debug_t *dbg)
{
    if(w > LD_MAX_W) return result_none(out);

    const int rows    = clamp_rows(p->rows);
    const int radius  = frac_len(p->peak_radius_frac, w);
    const int max_run = frac_len(p->peak_max_width_frac, w);
    float v[LD_MAX_W];
    float xs[LD_MAX_ROWS], ys[LD_MAX_ROWS];
    int   n = 0;

    for(int i = 0; i < rows; i++){
        const int row = scan_row(p, h, i, rows);
        row_to_float(img + row * w, w, v);

        float cx;
        if(!find_peak(v, w, radius, p->peak_min_contrast, max_run, p->peak_cut, p->polarity, &cx))
            continue;

        xs[n] = cx;
        ys[n] = (float)row + 0.5f;
        line_debug_add(dbg, xs[n], ys[n]);
        n++;
    }

    float a, b;
    if(!fit_line(xs, ys, 0, n, &a, &b)) return result_none(out);
    return result_from_line(out, p, a, b, w, h, (float)n / (float)rows);
}

/* =========================================================================
 * edges: per row, the strongest pair of opposite edges about one line width
 * apart. Ignores brightness levels entirely; soft shadows have no sharp
 * edges, and a finish line has no edges along the row.
 * ====================================================================== */

static bool ld_edges(const uint8_t *img, int w, int h, const line_params_t *p,
                     line_result_t *out, line_debug_t *dbg)
{
    if(w > LD_MAX_W) return result_none(out);

    const int rows = clamp_rows(p->rows);
    float v[LD_MAX_W];
    float xs[LD_MAX_ROWS], ys[LD_MAX_ROWS];
    int   n = 0;

    for(int i = 0; i < rows; i++){
        const int row = scan_row(p, h, i, rows);
        row_to_float(img + row * w, w, v);

        float cx, score;
        if(!edge_pair(v, w, p, &cx, &score)) continue;
        if(score < p->edge_min_score) continue;

        xs[n] = cx;
        ys[n] = (float)row + 0.5f;
        line_debug_add(dbg, xs[n], ys[n]);
        n++;
    }

    float a, b;
    if(!fit_line(xs, ys, 0, n, &a, &b)) return result_none(out);
    return result_from_line(out, p, a, b, w, h, (float)n / (float)rows);
}

/* =========================================================================
 * robust: the local detector on more rows, then a fit that throws out rows
 * far from the line and fits again. One bad row (noise, a marker, the
 * finish line) can no longer pull the result sideways.
 * ====================================================================== */

static bool ld_robust(const uint8_t *img, int w, int h, const line_params_t *p,
                      line_result_t *out, line_debug_t *dbg)
{
    if(w > LD_MAX_W) return result_none(out);

    const int rows    = clamp_rows(p->robust_rows);
    const int radius  = frac_len(p->peak_radius_frac, w);
    const int max_run = frac_len(p->peak_max_width_frac, w);
    float v[LD_MAX_W];
    float xs[LD_MAX_ROWS], ys[LD_MAX_ROWS];
    bool  use[LD_MAX_ROWS];
    int   n = 0;

    for(int i = 0; i < rows; i++){
        const int row = scan_row(p, h, i, rows);
        row_to_float(img + row * w, w, v);

        float cx;
        if(!find_peak(v, w, radius, p->peak_min_contrast, max_run, p->peak_cut, p->polarity, &cx))
            continue;

        xs[n] = cx;
        ys[n] = (float)row + 0.5f;
        n++;
    }

    float a, b;
    int kept = robust_fit(p, xs, ys, n, &a, &b, use);
    if(kept < p->robust_min_kept) return result_none(out);

    for(int i = 0; i < n; i++)
        if(use[i]) line_debug_add(dbg, xs[i], ys[i]);

    return result_from_line(out, p, a, b, w, h, (float)kept / (float)rows);
}

/* =========================================================================
 * projection: average the columns over two horizontal bands (near and far),
 * find the line in each averaged profile, join the two points. Averaging
 * many rows wipes out noise almost completely.
 * ====================================================================== */

static bool band_peak(const uint8_t *img, int w, int y0, int y1, const line_params_t *p, float *cx){
    if(y1 <= y0) return false;

    float v[LD_MAX_W];
    for(int x = 0; x < w; x++) v[x] = 0.0f;
    for(int y = y0; y < y1; y++){
        const uint8_t *px = img + y * w;
        for(int x = 0; x < w; x++) v[x] += (float)px[x];
    }
    const float k = 1.0f / (float)(y1 - y0);
    for(int x = 0; x < w; x++) v[x] *= k;

    return find_peak(v, w, frac_len(p->peak_radius_frac, w), p->proj_min_contrast,
                     frac_len(p->proj_max_width_frac, w), p->peak_cut, p->polarity, cx);
}

static bool ld_projection(const uint8_t *img, int w, int h, const line_params_t *p,
                          line_result_t *out, line_debug_t *dbg)
{
    if(w > LD_MAX_W) return result_none(out);

    const int near0 = line_frac_px(p->proj_near_top, h);
    const int near1 = line_frac_px(p->proj_near_bottom, h);
    const int far0  = line_frac_px(p->proj_far_top, h);
    const int far1  = near0;

    float x_near, x_far;
    const bool got_near = band_peak(img, w, near0, near1, p, &x_near);
    const bool got_far  = band_peak(img, w, far0,  far1,  p, &x_far);
    const float y_near = 0.5f * (float)(near0 + near1);
    const float y_far  = 0.5f * (float)(far0 + far1);

    if(got_near) line_debug_add(dbg, x_near, y_near);
    if(got_far)  line_debug_add(dbg, x_far,  y_far);

    if(got_near && got_far && y_near != y_far){
        const float b = (x_near - x_far) / (y_near - y_far);
        const float a = x_near - b * y_near;
        return result_from_line(out, p, a, b, w, h, 1.0f);
    }
    if(got_near){                                   /* offset only */
        out->found       = true;
        out->offset_px   = x_near - 0.5f * (float)w;
        out->heading_deg = NAN;
        out->confidence  = 0.5f;
        return true;
    }
    return result_none(out);
}

/* =========================================================================
 * Registry
 * ====================================================================== */

const line_algo_t line_algos[] = {
    { "baseline",   ld_baseline   },
    { "multirow",   ld_multirow   },
    { "otsu",       ld_otsu       },
    { "local",      ld_local      },
    { "edges",      ld_edges      },
    { "robust",     ld_robust     },
    { "projection", ld_projection },
};

const int line_algo_count = (int)(sizeof(line_algos) / sizeof(line_algos[0]));
