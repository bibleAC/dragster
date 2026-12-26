#include "app.h"

#include <math.h>
#include <string.h>

#include "core_pins.h" /* micros() */

static uint8_t frame[Y_FRAME_BYTES] __attribute__((aligned(32)));

static void on_frame(void *ctx) {
    (void) ctx;
    BaseType_t woken = pdFALSE;
    vTaskNotifyGiveFromISR(vision_task_handle, &woken);
    portYIELD_FROM_ISR(woken);
}

void vision_task(void *arg) {
    (void) arg;
    capture_set_frame_callback(on_frame, NULL);
    capture_start();

    uint32_t last_no = 0, last_t = 0, last_log_t = 0;
    uint32_t cam_dropped = 0, log_dropped = 0, row_dropped = 0;
    bool was_logging = false;

    for(;;) {
        if(ulTaskNotifyTake(
               pdTRUE,
               pdMS_TO_TICKS(VISION_TIMEOUT_MS)
           ) == 0)
            continue; /* camera stall */

        const uint32_t t0 = micros();
        const uint32_t no = capture_copy_latest(frame, sizeof frame);
        if(no == 0 || no == last_no) continue;
        const uint32_t copy_us = micros() - t0;
        if(last_no != 0) cam_dropped += no - last_no - 1;
        const uint32_t loop_us = last_t != 0 ? t0 - last_t : 0;
        last_no = no;
        last_t = t0;

        /* ---- line detection and steering go here ---- */
        const line_result_t result = {
            .found = false,
            .heading_deg = NAN
        };

        const bool is_logging = (xEventGroupGetBits(run_events) &
                                 RUN_LOGGING) != 0;
        if(is_logging &&
           !was_logging) { /* new run: counters from zero */
            log_dropped = row_dropped = 0;
            last_log_t = t0 -
                LOG_PERIOD_US; /* log the first frame right away */
        }
        was_logging = is_logging;
        if(!is_logging) continue;

        /* Metrics row, every frame. */
        const log_msg_t row = {
            .kind = LOG_MSG_ROW,
            .row = {
                .t_us = t0,
                .frame_no = no,
                .cam_dropped = cam_dropped,
                .loop_us = loop_us,
                .copy_us = copy_us,
                .log_dropped = log_dropped,
                .row_dropped = row_dropped,
            },
        };
        if(xQueueSend(log_q, &row, 0) != pdTRUE) row_dropped++;

        /* The frame itself, every LOG_PERIOD_US. */
        if(t0 - last_log_t < LOG_PERIOD_US) continue;
        last_log_t = t0;

        log_buf_t *buf;
        if(xQueueReceive(free_q, &buf, 0) != pdTRUE) {
            log_dropped++; /* SD card behind: skip this one */
            continue;
        }
        /* Fields not named are zero; seq and run tag are set by the log task. */
        buf->rec = (runlog_record_t) {
            .t_us = t0,
            .frame_no = no,
            .dropped = cam_dropped,
            .loop_us = loop_us,
            .flags = RUNLOG_F_PIXELS,
        };
        runlog_set_detection(&buf->rec, &result, NULL);
        memcpy(buf->pixels, frame, sizeof buf->pixels);

        const log_msg_t msg = {.kind = LOG_MSG_FRAME, .frame = buf};
        if(xQueueSend(log_q, &msg, 0) != pdTRUE) {
            xQueueSend(
                free_q,
                &buf,
                0
            ); /* queue full: give the buffer back */
            log_dropped++;
        }
    }
}
