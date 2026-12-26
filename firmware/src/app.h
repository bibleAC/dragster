/*
 * Shared between the tasks: settings, the metrics CSV columns, the frame
 * buffer pool and the log queue.
 *
 *   vision (prio 4)  waits for each camera frame, copies it, (later: detects
 *                    the line and steers), sends a CSV row every frame and a
 *                    frame every LOG_PERIOD_US to the log task
 *   log    (prio 2)  owns the SD card: writes run_NNNN.log (frames, format in
 *                    lib/runlog/runlog.h) and run_NNNN.csv (metrics)
 *   usb    (prio 1)  owns Serial: with the PC viewer connected it answers
 *                    frame requests and camera register reads/writes; it
 *                    also decides when a run is logged
 *
 * Frames reach the log task through a pool of LOG_POOL buffers that go round
 * two queues: free_q (empty, for vision) and log_q (to be written, for log).
 * Each buffer is always in exactly one place, so nothing is ever written to
 * the SD card while it is being filled, and vision never waits: if no buffer
 * is free it skips that frame and counts it.
 */
#pragma once

/* Plain C, so both the .c and the .cpp files can use it. The .cpp files are
 * only the ones that need a C++ library (SdFat, Serial, Wire). */
#include "FreeRTOS.h"  // IWYU pragma: keep  (task.h and queue.h refuse to compile without it first)
#include "task.h"
#include "queue.h"

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#include "capture.h"
#include "runlog.h"
#include "sccb.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ---------- settings ---------- */

#define LOG_PERIOD_US       50000u              /* one logged frame every 50 ms */
#define LOG_POOL            2                   /* frame buffers between vision and log */
#define LOG_QUEUE_LEN       64                  /* CSV rows + frames waiting for the SD card */
#define LOG_PREALLOC_BYTES  (256ull << 20)      /* contiguous space per run: ~165 s at 20 frames/s */
#define LOG_SYNC_MS         1000u               /* CSV and log size saved to the card this often */

#define USB_SETTLE_MS       2000u               /* at boot: time for the PC to open the port */
#define USB_DEBOUNCE_MS     300u                /* connection must be stable this long to switch */

#define VISION_TIMEOUT_MS   100u                /* no frame for this long counts as a camera stall */

#define STATUS_LED_PIN      5                   /* LED on = logging. Not 13: that is the TFT's SPI clock */
#define PIN_OUT             1                   /* pinMode() value for an output (Arduino's OUTPUT) */

/* ---------- metrics CSV ----------
 *
 * One row per camera frame while logging; the viewer plots every column.
 * The columns are listed once, here: this list makes the fields of csv_row_t
 * and, in logger.cpp, the CSV header and each row. To log something new, add
 * a line here and fill it in vision.c. All fields are uint32_t.
 * t_us must stay first: the viewer uses it to place rows in time. */
#define CSV_COLUMNS(X)                                                          \
    X(t_us)                             /* micros() when the frame was taken */ \
    X(frame_no)                         /* camera frame number */               \
    X(cam_dropped)                      /* camera frames vision missed, total */\
    X(loop_us)                          /* time since the previous frame */     \
    X(copy_us)                          /* time to copy the frame out */        \
    X(log_dropped)                      /* frames not logged: no free buffer */ \
    X(row_dropped)                      /* CSV rows not logged: queue full */

#define CSV_FIELD(name) uint32_t name;
typedef struct {
    CSV_COLUMNS(CSV_FIELD)
} csv_row_t;
#undef CSV_FIELD

/* ---------- frame buffers ---------- */

/* One record of the run log exactly as it goes to the card: the telemetry
 * block, then the pixels. A whole number of sectors, so it is written with a
 * single call. */
typedef struct {
    runlog_record_t rec;
    uint8_t         pad[RUNLOG_TELEMETRY_BYTES - sizeof(runlog_record_t)];
    uint8_t         pixels[Y_FRAME_BYTES];
} log_buf_t;

static_assert(sizeof(log_buf_t) % RUNLOG_SECTOR == 0, "log_buf_t must be whole sectors");

/* ---------- log queue ---------- */

enum {
    LOG_MSG_START,                      /* open a new run */
    LOG_MSG_STOP,                       /* close the run */
    LOG_MSG_ROW,                        /* one CSV row */
    LOG_MSG_FRAME,                      /* a pool buffer to write, then return to free_q */
};

typedef struct {
    uint8_t kind;                       /* LOG_MSG_* */
    union {
        csv_row_t  row;
        log_buf_t *frame;
    };
} log_msg_t;

/* ---------- shared state (defined in main.cpp) ---------- */

extern QueueHandle_t free_q;            /* log_buf_t * that vision may fill */
extern QueueHandle_t log_q;             /* log_msg_t for the log task */
extern TaskHandle_t  vision_task_handle;
extern sccb_dev_t    camera_sccb;       /* the OV7725 on Wire2: setup(), then the usb task only */

/* The log task tells vision when a run is open on the SD card (vision.c).
 * Set only after the run's files are ready, so vision never sends rows early. */
void vision_set_logging(bool on);

/* Task entry points. */
void vision_task(void *arg);
void log_task(void *arg);
void usb_task(void *arg);
void radio_task(void *args); 

/* Called from setup(), before the scheduler starts: SD card present? */
bool log_init(void);

#ifdef __cplusplus
}
#endif
