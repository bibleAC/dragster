#pragma once

/* Every firmware file is C++, written as plain C. The shared dragster/lib
 * headers keep their own extern "C" guards, since the PC tools build them as C. */
#include "FreeRTOS.h" // IWYU pragma: keep  (task.h and queue.h refuse to compile without it first)
#include "task.h"
#include "queue.h"
#include "event_groups.h"

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#include "capture.h"
#include "runlog.h"
#include "sccb.h"

/* ---------- settings ---------- */

#define LOG_PERIOD_US 50000u
#define LOG_POOL 2
#define LOG_QUEUE_LEN 64
#define LOG_PREALLOC_BYTES (256ull << 20)
#define LOG_SYNC_MS 1000u

#define USB_SETTLE_MS 2000u
#define USB_DEBOUNCE_MS 300u

#define VISION_TIMEOUT_MS 100u

#define STATUS_LED_PIN 5
#define PIN_OUT 1

/* ---------- metrics CSV ---------- */
typedef struct {
    uint32_t t_us;        /* micros() when the frame was taken */
    uint32_t frame_no;    /* camera frame number */
    uint32_t cam_dropped; /* camera frames vision missed, total */
    uint32_t loop_us;     /* time since the previous frame */
    uint32_t copy_us;     /* time to copy the frame out */
    uint32_t log_dropped; /* frames not logged: no free buffer */
    uint32_t row_dropped; /* CSV rows not logged: queue full */
} csv_row_t;

/* ---------- frame buffers ---------- */

typedef struct {
    runlog_record_t rec;
    uint8_t pad[RUNLOG_TELEMETRY_BYTES - sizeof(runlog_record_t)];
    uint8_t pixels[Y_FRAME_BYTES];
} log_buf_t;

static_assert(
    sizeof(log_buf_t) % RUNLOG_SECTOR == 0,
    "log_buf_t must be whole sectors"
);

/* ---------- log queue ---------- */

enum {
    LOG_MSG_START, /* open a new run */
    LOG_MSG_STOP,  /* close the run */
    LOG_MSG_ROW,   /* one CSV row */
    LOG_MSG_FRAME, /* a pool buffer to write, then return to free_q */
};

typedef struct {
    uint8_t kind; /* LOG_MSG_* */
    union {
        csv_row_t row;
        log_buf_t *frame;
    };
} log_msg_t;

/* ---------- shared state (defined in main.cpp) ---------- */

extern QueueHandle_t free_q; /* log_buf_t * that vision may fill */
extern QueueHandle_t log_q;  /* log_msg_t for the log task */
extern TaskHandle_t vision_task_handle;
extern sccb_dev_t
    camera_sccb; /* the OV7725 on Wire2: setup(), then the usb task only */

#define RUN_LOGGING (1u << 0)
extern EventGroupHandle_t run_events;

/* Task entry points. */
void vision_task(void *arg);
void log_task(void *arg);
void usb_task(void *arg);
void radio_task(void *args);

/* Called from setup(), before the scheduler starts: SD card present? */
bool log_init(void);
