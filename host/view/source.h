/*
 * source: where the viewer's frames come from, behind one interface.
 *
 *   log   a run log from the SD card (lib/runlog/runlog.h). Telemetry of every
 *         record is read at open; pixels are read from the file on demand.
 *   live  frames arriving from the Teensy over USB, kept in a ring buffer of
 *         the last `cap` frames, each with a runlog_record_t filled in by the
 *         viewer (PC detection, timing, sharpness). It can be saved as a log.
 *
 *   csv   only the robot's metrics CSV (see csv.h), no frames: plots only.
 *
 * A log can have a metrics CSV attached (source_attach_csv): its columns are
 * matched to the records by seq, time or row number, and read with
 * source_csv_value.
 *
 * Records are addressed by a logical index 0..count-1, oldest first. In live
 * mode the oldest frame drops out when the ring is full, so the viewer keeps
 * its position as a record seq (source_seq / source_find_seq), which does not
 * change while a frame is in the buffer.
 */
#ifndef SOURCE_H
#define SOURCE_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "csv.h"
#include "runlog.h"

typedef struct {
    bool             live;
    const char      *path;              /* log file */
    runlog_header_t  hdr;               /* live: built from the first frame */

    FILE            *f;                 /* log only */
    uint8_t         *scratch;           /* log: pixels of the last record read */
    int              scratch_of;        /* which record is in scratch, -1 none */

    runlog_record_t *rec;               /* log: all records; live: ring */
    float           *t_ms;              /* time of each record since t0 */
    uint8_t         *ring_px;           /* live: cap frames of pixels */
    int              cap;               /* live ring size */
    int              head;              /* live: ring slot of logical index 0 */
    int              n;
    uint32_t         t0_us;             /* time of the first record ever */
    uint32_t         next_seq;          /* live: seq for the next pushed frame */

    csv_t            csv;               /* metrics; csv.cols == 0 if none */
    const char      *csv_path;
    int             *csv_row;           /* CSV row of each record, -1 none */
    float           *csv_t_ms;          /* log + timed CSV: each row's time on the log's clock */
    bool             csv_timed;         /* rows have their own times (t_us / t_ms column) */
    bool             csv_only;          /* no log: records are the CSV rows */
    bool             time_is_rows;      /* csv_only without a time column: t_ms is the row number */
} source_t;

bool source_open_log(source_t *s, const char *path);
bool source_open_csv(source_t *s, const char *path);
/* Metrics CSV for an open log; false if it can't be read (the log stays usable). */
bool source_attach_csv(source_t *s, const char *path);
/* Value of CSV column col for record i, NAN if none. */
float source_csv_value(const source_t *s, int i, int col);
/* Timed CSV next to a log: rows are plotted at their own times, so metrics
 * logged every frame show at full rate even if frames were logged less often. */
int   source_csv_row_at(const source_t *s, float t_ms);   /* last row at or before t, -1 none */
void source_init_live(source_t *s, int cap);
void source_close(source_t *s);

int                    source_count(const source_t *s);
const runlog_record_t *source_rec(const source_t *s, int i);
float                  source_t_ms(const source_t *s, int i);
uint32_t               source_seq(const source_t *s, int i);
/* Logical index of the record with this seq, clamped to the buffer. */
int                    source_find_seq(const source_t *s, uint32_t seq);
/* Last record at or before time t (ms). */
int                    source_index_at(const source_t *s, float t_ms);
/* Pixels of record i, or NULL if it has none. Valid until the next call. */
const uint8_t         *source_pixels(source_t *s, int i);
/* Pixels of record i copied into buf (hdr.pixel_bytes), for going through
 * the run without touching what source_pixels returned. False if none. */
bool                   source_read_pixels(source_t *s, int i, uint8_t *buf);
/* Camera frames dropped over the whole source (log only). */
uint32_t               source_dropped(const source_t *s);

/* Live: add a frame (pixels are copied). rec->seq and rec->magic are filled
 * in here. A different frame size empties the buffer first. */
bool source_push(source_t *s, const uint8_t *px, int w, int h, const runlog_record_t *rec);

/* Write records [first, last] as a run log (live: algo, params and note go in the header). */
bool source_save(source_t *s, const char *path, int first, int last, const char *algo,
                 const line_params_t *params, const char *note);

#endif
