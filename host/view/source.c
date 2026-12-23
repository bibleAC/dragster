#define _POSIX_C_SOURCE 200809L         /* fseeko / ftello */

#include "source.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

/* ---------- log file ---------- */

bool source_open_log(source_t *s, const char *path) {
    memset(s, 0, sizeof *s);
    s->path = path;
    s->scratch_of = -1;
    s->f = fopen(path, "rb");
    if (s->f == NULL) {
        perror(path);
        return false;
    }

    static uint8_t block[RUNLOG_HEADER_BYTES];
    if (fread(block, sizeof block, 1, s->f) != 1) {
        fprintf(stderr, "%s: too short for a run log\n", path);
        return false;
    }
    memcpy(&s->hdr, block, sizeof s->hdr);
    runlog_header_t *h = &s->hdr;
    if (h->magic != RUNLOG_MAGIC) {
        fprintf(stderr, "%s: not a run log (bad magic)\n", path);
        return false;
    }
    if (h->version != RUNLOG_VERSION) {
        fprintf(stderr, "%s: log version %u, this viewer reads %u\n", path, h->version, RUNLOG_VERSION);
        return false;
    }
    if (h->header_bytes < sizeof *h || h->telemetry_bytes < sizeof(runlog_record_t) ||
        h->record_bytes < h->telemetry_bytes + h->pixel_bytes ||
        (h->pixel_bytes != 0 && h->pixel_bytes != (uint32_t) h->width * h->height)) {
        fprintf(stderr, "%s: inconsistent sizes in the header\n", path);
        return false;
    }
    if (h->params_bytes != sizeof(line_params_t))
        fprintf(stderr, "%s: warning: line_params_t is %u bytes in the log, %zu here "
                        "(firmware and PC built from different linedet.h?)\n",
                path, h->params_bytes, sizeof(line_params_t));
    h->algo[RUNLOG_NAME_LEN - 1] = '\0';
    h->note[sizeof h->note - 1]  = '\0';
    if (h->channel_count > RUNLOG_MAX_CHANNELS) h->channel_count = RUNLOG_MAX_CHANNELS;
    for (uint32_t c = 0; c < h->channel_count; c++) h->channel[c][RUNLOG_NAME_LEN - 1] = '\0';

    /* How many records: from the header, or from the file size after a crash. */
    if (fseeko(s->f, 0, SEEK_END) != 0) {
        perror(path);
        return false;
    }
    const off_t size = ftello(s->f);
    uint64_t max_n = size > (off_t) h->header_bytes ? ((uint64_t) size - h->header_bytes) / h->record_bytes : 0;
    if (h->record_count != 0 && h->record_count < max_n) max_n = h->record_count;
    if (max_n == 0) {
        fprintf(stderr, "%s: no records\n", path);
        return false;
    }

    s->rec     = calloc(max_n, sizeof *s->rec);
    s->t_ms    = calloc(max_n, sizeof *s->t_ms);
    s->scratch = calloc(1, h->pixel_bytes > 0 ? h->pixel_bytes : 1);
    if (s->rec == NULL || s->t_ms == NULL || s->scratch == NULL) {
        fprintf(stderr, "out of memory\n");
        return false;
    }

    /* Read every telemetry block; stop at the first one that was never written. */
    for (uint64_t i = 0; i < max_n; i++) {
        runlog_record_t *r = &s->rec[i];
        if (fseeko(s->f, (off_t) runlog_record_offset(h, (uint32_t) i), SEEK_SET) != 0 ||
            fread(r, sizeof *r, 1, s->f) != 1 || r->magic != RUNLOG_RECORD_MAGIC || r->seq != i ||
            r->run_tag != (uint16_t) (h->run_id & 0xFFFFu))      /* an older run's leftovers */
            break;
        s->n++;
    }
    if (s->n == 0) {
        fprintf(stderr, "%s: first record is not valid\n", path);
        return false;
    }
    if ((uint64_t) s->n < max_n)
        fprintf(stderr, "%s: %d valid records (of %llu expected)\n", path, s->n, (unsigned long long) max_n);
    s->t0_us = s->rec[0].t_us;
    for (int i = 0; i < s->n; i++) s->t_ms[i] = (float) (uint32_t) (s->rec[i].t_us - s->t0_us) / 1000.0f;
    return true;
}

/* ---------- metrics CSV ---------- */

/* Row of c whose key is nearest to t, moving forward from *j (frames and
 * rows both go forward in time), or -1 if none is within max_diff. */
static int nearest_row(const csv_t *c, int *j, double t, double max_diff) {
    while (*j + 1 < c->rows && (isnan(c->key[*j + 1]) || c->key[*j + 1] <= t)) (*j)++;
    int best = -1;
    for (int k = *j; k <= *j + 1 && k < c->rows; k++)
        if (!isnan(c->key[k]) && (best < 0 || fabs(c->key[k] - t) < fabs(c->key[best] - t))) best = k;
    return best >= 0 && fabs(c->key[best] - t) <= max_diff ? best : -1;
}

bool source_attach_csv(source_t *s, const char *path) {
    csv_t c;
    if (!csv_load(&c, path)) return false;
    int *row_of = malloc((size_t) (s->n > 0 ? s->n : 1) * sizeof *row_of);
    if (row_of == NULL) {
        csv_free(&c);
        return false;
    }
    int matched = 0, j = 0;
    for (int i = 0; i < s->n; i++) {
        const runlog_record_t *r = &s->rec[i];
        int row = -1;
        switch (c.key_kind) {
        case CSV_KEY_SEQ:
            /* rows are usually in order: try the same index first */
            if (i < c.rows && c.key[i] == (double) r->seq) row = i;
            else for (int k = 0; k < c.rows; k++) if (c.key[k] == (double) r->seq) { row = k; break; }
            break;
        case CSV_KEY_US: row = nearest_row(&c, &j, (double) r->t_us, 50000.0); break;
        case CSV_KEY_MS: row = nearest_row(&c, &j, (double) r->t_us / 1000.0, 50.0); break;
        case CSV_KEY_NONE: row = i < c.rows ? i : -1; break;
        }
        row_of[i] = row;
        matched += row >= 0;
    }
    /* Rows with their own time: place them on the log's clock. */
    float *t_ms = NULL;
    if (c.key_kind == CSV_KEY_US || c.key_kind == CSV_KEY_MS) {
        t_ms = malloc((size_t) (c.rows > 0 ? c.rows : 1) * sizeof *t_ms);
        if (t_ms != NULL) {
            const double t0 = c.key_kind == CSV_KEY_US ? (double) s->t0_us : (double) s->t0_us / 1000.0;
            const double to_ms = c.key_kind == CSV_KEY_US ? 1.0 / 1000.0 : 1.0;
            for (int k = 0; k < c.rows; k++) t_ms[k] = (float) ((c.key[k] - t0) * to_ms);
        }
    }
    csv_free(&s->csv);
    free(s->csv_row);
    free(s->csv_t_ms);
    s->csv       = c;
    s->csv_row   = row_of;
    s->csv_t_ms  = t_ms;
    s->csv_timed = t_ms != NULL;
    s->csv_path  = path;
    static const char *const how[] = { "row number", "seq", "t_us", "t_ms" };
    printf("%s: %d metrics, %d of %d frames matched by %s\n", path,
           c.cols - (c.key_col >= 0 ? 1 : 0), matched, s->n, how[c.key_kind]);
    return true;
}

bool source_open_csv(source_t *s, const char *path) {
    memset(s, 0, sizeof *s);
    s->path = path;
    s->scratch_of = -1;
    s->csv_only = true;
    if (!csv_load(&s->csv, path)) return false;
    s->csv_path = path;
    const csv_t *c = &s->csv;
    if (c->rows == 0) {
        fprintf(stderr, "%s: no rows\n", path);
        return false;
    }
    s->rec     = calloc((size_t) c->rows, sizeof *s->rec);
    s->t_ms    = calloc((size_t) c->rows, sizeof *s->t_ms);
    s->csv_row = calloc((size_t) c->rows, sizeof *s->csv_row);
    if (s->rec == NULL || s->t_ms == NULL || s->csv_row == NULL) {
        fprintf(stderr, "out of memory\n");
        return false;
    }
    const bool timed = c->key_kind == CSV_KEY_US || c->key_kind == CSV_KEY_MS;
    s->time_is_rows = !timed;
    const double k0 = timed ? c->key[0] : 0.0;
    for (int i = 0; i < c->rows; i++) {
        runlog_record_t *r = &s->rec[i];
        r->magic = RUNLOG_RECORD_MAGIC;
        r->seq   = (uint32_t) i;
        double ms = (double) i;
        if (timed && !isnan(c->key[i])) ms = (c->key[i] - k0) / (c->key_kind == CSV_KEY_US ? 1000.0 : 1.0);
        s->t_ms[i]    = (float) ms;
        r->t_us       = (uint32_t) (ms * 1000.0);
        s->csv_row[i] = i;
    }
    s->n = c->rows;
    printf("%s: %d metrics, %d rows (no frames)\n", path, c->cols - (c->key_col >= 0 ? 1 : 0), c->rows);
    return true;
}

int source_csv_row_at(const source_t *s, float t) {
    if (!s->csv_timed || s->csv.rows == 0 || t < s->csv_t_ms[0]) return -1;
    int lo = 0, hi = s->csv.rows - 1;
    while (lo < hi) {
        const int mid = (lo + hi + 1) / 2;
        if (s->csv_t_ms[mid] <= t) lo = mid;
        else                       hi = mid - 1;
    }
    return lo;
}

float source_csv_value(const source_t *s, int i, int col) {
    if (s->csv_row == NULL || i < 0 || i >= s->n) return NAN;
    return csv_get(&s->csv, s->csv_row[i], col);    /* logs and CSVs aren't rings: i is the slot */
}

/* ---------- live ring ---------- */

void source_init_live(source_t *s, int cap) {
    memset(s, 0, sizeof *s);
    s->live = true;
    s->cap = cap;
    s->scratch_of = -1;
    s->path = "live";
}

static bool live_alloc(source_t *s, int w, int h) {
    free(s->rec);
    free(s->t_ms);
    free(s->ring_px);
    s->rec     = calloc((size_t) s->cap, sizeof *s->rec);
    s->t_ms    = calloc((size_t) s->cap, sizeof *s->t_ms);
    s->ring_px = malloc((size_t) s->cap * (size_t) w * (size_t) h);
    s->n = s->head = 0;
    if (s->rec == NULL || s->t_ms == NULL || s->ring_px == NULL) return false;

    runlog_header_t *hd = &s->hdr;
    memset(hd, 0, sizeof *hd);
    hd->magic           = RUNLOG_MAGIC;
    hd->version         = RUNLOG_VERSION;
    hd->header_bytes    = RUNLOG_HEADER_BYTES;
    hd->telemetry_bytes = RUNLOG_TELEMETRY_BYTES;
    hd->pixel_bytes     = (uint32_t) (w * h);
    hd->record_bytes    = runlog_record_bytes(hd->pixel_bytes);
    hd->width           = (uint16_t) w;
    hd->height          = (uint16_t) h;
    hd->params_bytes    = sizeof(line_params_t);
    return true;
}

bool source_push(source_t *s, const uint8_t *px, int w, int h, const runlog_record_t *rec) {
    if (s->ring_px == NULL || w != s->hdr.width || h != s->hdr.height) {
        const uint32_t keep_ch = s->hdr.channel_count;
        char names[RUNLOG_MAX_CHANNELS][RUNLOG_NAME_LEN];
        memcpy(names, s->hdr.channel, sizeof names);
        if (!live_alloc(s, w, h)) {
            fprintf(stderr, "out of memory for the frame buffer\n");
            return false;
        }
        s->hdr.channel_count = keep_ch;
        memcpy(s->hdr.channel, names, sizeof names);
        s->t0_us = rec->t_us;
    }

    int slot;
    if (s->n < s->cap) {
        slot = (s->head + s->n) % s->cap;
        s->n++;
    } else {
        slot = s->head;                 /* overwrite the oldest */
        s->head = (s->head + 1) % s->cap;
    }
    if (slot == s->scratch_of) s->scratch_of = -1;

    s->rec[slot]       = *rec;
    s->rec[slot].magic = RUNLOG_RECORD_MAGIC;
    s->rec[slot].seq   = s->next_seq++;
    s->t_ms[slot]      = (float) (uint32_t) (rec->t_us - s->t0_us) / 1000.0f;
    memcpy(s->ring_px + (size_t) slot * s->hdr.pixel_bytes, px, s->hdr.pixel_bytes);
    return true;
}

/* ---------- access ---------- */

static int slot_of(const source_t *s, int i) {
    return s->live ? (s->head + i) % s->cap : i;
}

int source_count(const source_t *s) {
    return s->n;
}

const runlog_record_t *source_rec(const source_t *s, int i) {
    return &s->rec[slot_of(s, i)];
}

float source_t_ms(const source_t *s, int i) {
    return s->t_ms[slot_of(s, i)];
}

uint32_t source_seq(const source_t *s, int i) {
    return source_rec(s, i)->seq;
}

int source_find_seq(const source_t *s, uint32_t seq) {
    if (s->n == 0) return 0;
    const uint32_t first = source_seq(s, 0);
    if (seq < first) return 0;
    const uint32_t i = seq - first;
    return i >= (uint32_t) s->n ? s->n - 1 : (int) i;
}

int source_index_at(const source_t *s, float t) {
    if (s->n == 0) return 0;
    int lo = 0, hi = s->n - 1;
    if (t <= source_t_ms(s, 0)) return 0;
    if (t >= source_t_ms(s, hi)) return hi;
    while (lo < hi) {
        const int mid = (lo + hi + 1) / 2;
        if (source_t_ms(s, mid) <= t) lo = mid;
        else                          hi = mid - 1;
    }
    return lo;
}

const uint8_t *source_pixels(source_t *s, int i) {
    const runlog_header_t *h = &s->hdr;
    if (i < 0 || i >= s->n || h->pixel_bytes == 0) return NULL;
    const int slot = slot_of(s, i);
    if (!(s->rec[slot].flags & RUNLOG_F_PIXELS)) return NULL;
    if (s->live) return s->ring_px + (size_t) slot * h->pixel_bytes;

    if (s->scratch_of != i) {
        const off_t at = (off_t) (runlog_record_offset(h, (uint32_t) i) + h->telemetry_bytes);
        if (fseeko(s->f, at, SEEK_SET) != 0 || fread(s->scratch, h->pixel_bytes, 1, s->f) != 1) {
            s->scratch_of = -1;
            return NULL;                /* record cut off at the end of a crashed run */
        }
        s->scratch_of = i;
    }
    return s->scratch;
}

bool source_read_pixels(source_t *s, int i, uint8_t *buf) {
    const runlog_header_t *h = &s->hdr;
    if (i < 0 || i >= s->n || h->pixel_bytes == 0) return false;
    const int slot = slot_of(s, i);
    if (!(s->rec[slot].flags & RUNLOG_F_PIXELS)) return false;
    if (s->live) {
        memcpy(buf, s->ring_px + (size_t) slot * h->pixel_bytes, h->pixel_bytes);
        return true;
    }
    if (s->scratch_of == i) {
        memcpy(buf, s->scratch, h->pixel_bytes);
        return true;
    }
    const off_t at = (off_t) (runlog_record_offset(h, (uint32_t) i) + h->telemetry_bytes);
    return fseeko(s->f, at, SEEK_SET) == 0 && fread(buf, h->pixel_bytes, 1, s->f) == 1;
}

uint32_t source_dropped(const source_t *s) {
    if (s->n == 0) return 0;
    return source_rec(s, s->n - 1)->dropped - source_rec(s, 0)->dropped;
}

/* ---------- save ---------- */

bool source_save(source_t *s, const char *path, int first, int last, const char *algo,
                 const line_params_t *params, const char *note) {
    if (s->n == 0 || first < 0 || last >= s->n || first > last) return false;
    FILE *f = fopen(path, "wb");
    if (f == NULL) {
        perror(path);
        return false;
    }

    static uint8_t header_block[RUNLOG_HEADER_BYTES];
    memset(header_block, 0, sizeof header_block);
    runlog_header_t *hd = (runlog_header_t *) header_block;
    *hd = s->hdr;
    hd->record_count = (uint32_t) (last - first + 1);
    if (algo != NULL)   snprintf(hd->algo, sizeof hd->algo, "%s", algo);
    if (params != NULL) hd->params = *params;
    if (note != NULL)   snprintf(hd->note, sizeof hd->note, "%s", note);
    bool ok = fwrite(header_block, sizeof header_block, 1, f) == 1;

    uint8_t *rec_buf = calloc(1, hd->record_bytes);
    ok = ok && rec_buf != NULL;
    for (int i = first; ok && i <= last; i++) {
        memset(rec_buf, 0, hd->telemetry_bytes);
        runlog_record_t *r = (runlog_record_t *) rec_buf;
        *r = *source_rec(s, i);
        r->seq = (uint32_t) (i - first);        /* a log counts from 0 */
        const uint8_t *px = source_pixels(s, i);
        if (px != NULL) memcpy(rec_buf + hd->telemetry_bytes, px, hd->pixel_bytes);
        else            r->flags &= ~RUNLOG_F_PIXELS;
        ok = fwrite(rec_buf, hd->record_bytes, 1, f) == 1;
    }
    free(rec_buf);
    if (fclose(f) != 0) ok = false;
    if (!ok) perror(path);
    return ok;
}

void source_close(source_t *s) {
    csv_free(&s->csv);
    free(s->csv_row);
    free(s->csv_t_ms);
    if (s->f) fclose(s->f);
    free(s->rec);
    free(s->t_ms);
    free(s->ring_px);
    free(s->scratch);
    memset(s, 0, sizeof *s);
}
