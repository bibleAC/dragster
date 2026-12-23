#ifndef RUNLOG_H
#define RUNLOG_H

#include <stddef.h>
#include <stdint.h>

#include "linedet.h"

/* The firmware's main.cpp includes this too. */
#ifdef __cplusplus
#define RUNLOG_ASSERT static_assert
#else
#define RUNLOG_ASSERT _Static_assert
#endif

#define RUNLOG_MAGIC            0x474C5244u     /* "DRLG" in the file */
#define RUNLOG_RECORD_MAGIC     0x4D415246u     /* "FRAM" in the file */
#define RUNLOG_VERSION          1u

#define RUNLOG_SECTOR           512u
#define RUNLOG_HEADER_BYTES     4096u
#define RUNLOG_TELEMETRY_BYTES  512u

#define RUNLOG_MAX_CHANNELS     16
#define RUNLOG_NAME_LEN         16              /* including the terminating 0 */
#define RUNLOG_MAX_POINTS       LINE_DEBUG_MAX
#define RUNLOG_POINT_SCALE      16.0f           /* debug points stored in 1/16 px */

/* runlog_record_t.flags */
#define RUNLOG_F_PIXELS         (1u << 0)       /* pixels in this record are valid */
#define RUNLOG_F_FOUND          (1u << 1)       /* the detection found a line */

typedef struct {
    uint32_t magic;                             /* RUNLOG_MAGIC */
    uint32_t version;                           /* RUNLOG_VERSION */
    uint32_t header_bytes;                      /* RUNLOG_HEADER_BYTES */
    uint32_t telemetry_bytes;                   /* RUNLOG_TELEMETRY_BYTES: pixels start here in a record */
    uint32_t record_bytes;                      /* telemetry_bytes + pixel_bytes, rounded up to 512 */
    uint32_t pixel_bytes;                       /* width * height, 0 if frames are not logged */
    uint16_t width, height;
    uint32_t record_count;                      /* filled in at close; 0 = unknown (count from the file) */
    uint32_t start_ms;                          /* millis() when the run started */
    uint32_t params_bytes;                      /* sizeof(line_params_t), to catch a mismatched build */
    uint32_t channel_count;                     /* used entries of channel[] */
    char     algo[RUNLOG_NAME_LEN];             /* name of the detection algorithm in line_algos[] */
    char     note[64];                          /* free text: firmware version, track, settings... */
    char     channel[RUNLOG_MAX_CHANNELS][RUNLOG_NAME_LEN];
    line_params_t params;                       /* detection parameters used for the run */
    uint32_t run_id;                            /* different for every run; records carry its low 16 bits */
} runlog_header_t;

typedef struct {
    uint32_t magic;                             /* RUNLOG_RECORD_MAGIC */
    uint32_t seq;                               /* record number, 0, 1, 2, ... */
    uint32_t t_us;                              /* micros() when the frame was captured */
    uint32_t frame_no;                          /* camera frame counter (gaps = frames not logged) */
    uint32_t dropped;                           /* camera frames dropped so far */
    uint32_t detect_us;                         /* time the detection took */
    uint32_t loop_us;                           /* time since the previous record */
    uint32_t flags;                             /* RUNLOG_F_* */

    /* Detection result, as in line_result_t. */
    float    offset_px;
    float    heading_deg;                       /* NAN if the algorithm gives no heading */
    float    confidence;
    uint16_t n_points;                          /* used entries of px/py */
    uint16_t run_tag;                           /* header.run_id & 0xFFFF */

    float    channel[RUNLOG_MAX_CHANNELS];      /* named in header.channel[] */

    int16_t  px[RUNLOG_MAX_POINTS];             /* debug points, 1/16 px */
    int16_t  py[RUNLOG_MAX_POINTS];
} runlog_record_t;

RUNLOG_ASSERT(sizeof(runlog_header_t) <= RUNLOG_HEADER_BYTES, "runlog header too big");
RUNLOG_ASSERT(sizeof(runlog_record_t) <= RUNLOG_TELEMETRY_BYTES, "runlog record too big");
RUNLOG_ASSERT(RUNLOG_HEADER_BYTES % RUNLOG_SECTOR == 0, "header must be whole sectors");
RUNLOG_ASSERT(RUNLOG_TELEMETRY_BYTES % RUNLOG_SECTOR == 0, "telemetry must be whole sectors");

/* Pin the layout: the Teensy (arm-gcc) and the PC (clang) must agree byte
 * for byte. If one of these fails, a field was added in the wrong place or
 * the compilers pad differently; bump RUNLOG_VERSION when changing it. */
RUNLOG_ASSERT(offsetof(runlog_header_t, record_count) == 28, "runlog header layout");
RUNLOG_ASSERT(offsetof(runlog_header_t, algo) == 44, "runlog header layout");
RUNLOG_ASSERT(offsetof(runlog_header_t, params) == 380, "runlog header layout");
RUNLOG_ASSERT(offsetof(runlog_header_t, run_id) == 380 + sizeof(line_params_t), "runlog header layout");
RUNLOG_ASSERT(offsetof(runlog_record_t, offset_px) == 32, "runlog record layout");
RUNLOG_ASSERT(offsetof(runlog_record_t, channel) == 48, "runlog record layout");
RUNLOG_ASSERT(offsetof(runlog_record_t, px) == 112, "runlog record layout");
RUNLOG_ASSERT(sizeof(runlog_record_t) == 368, "runlog record layout");

/* Bytes of one record for a frame of pixel_bytes (0 = telemetry only). */
static inline uint32_t runlog_record_bytes(uint32_t pixel_bytes) {
    const uint32_t n = RUNLOG_TELEMETRY_BYTES + pixel_bytes;
    return (n + RUNLOG_SECTOR - 1u) / RUNLOG_SECTOR * RUNLOG_SECTOR;
}

/* File offset of record i. */
static inline uint64_t runlog_record_offset(const runlog_header_t *h, uint32_t i) {
    return (uint64_t) h->header_bytes + (uint64_t) i * h->record_bytes;
}

/* Detection result + debug points -> record (the firmware calls this). */
static inline void runlog_set_detection(runlog_record_t *r, const line_result_t *res,
                                        const line_debug_t *dbg) {
    r->offset_px   = res->offset_px;
    r->heading_deg = res->heading_deg;
    r->confidence  = res->confidence;
    if (res->found) r->flags |= RUNLOG_F_FOUND;
    else            r->flags &= ~RUNLOG_F_FOUND;

    uint16_t n = 0;
    if (dbg != 0) {
        for (int i = 0; i < dbg->n && i < RUNLOG_MAX_POINTS; i++) {
            r->px[n] = (int16_t) (dbg->x[i] * RUNLOG_POINT_SCALE + (dbg->x[i] >= 0.0f ? 0.5f : -0.5f));
            r->py[n] = (int16_t) (dbg->y[i] * RUNLOG_POINT_SCALE + (dbg->y[i] >= 0.0f ? 0.5f : -0.5f));
            n++;
        }
    }
    r->n_points = n;
}

/* Record -> detection result + debug points (the viewer calls this). */
static inline void runlog_get_detection(const runlog_record_t *r, line_result_t *res,
                                        line_debug_t *dbg) {
    res->found       = (r->flags & RUNLOG_F_FOUND) != 0;
    res->offset_px   = r->offset_px;
    res->heading_deg = r->heading_deg;
    res->confidence  = r->confidence;
    if (dbg != 0) {
        const int n = r->n_points < RUNLOG_MAX_POINTS ? r->n_points : RUNLOG_MAX_POINTS;
        dbg->n = (uint8_t) n;
        for (int i = 0; i < n; i++) {
            dbg->x[i] = (float) r->px[i] / RUNLOG_POINT_SCALE;
            dbg->y[i] = (float) r->py[i] / RUNLOG_POINT_SCALE;
        }
    }
}

#endif
