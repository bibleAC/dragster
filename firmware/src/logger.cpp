/*
 * log task: the only code that touches the SD card once the scheduler runs.
 *
 * It blocks on log_q and handles, in order:
 *   START  open run_NNNN.log and run_NNNN.csv (next free number), reserve
 *          LOG_PREALLOC_BYTES of contiguous space for the log, write both headers
 *   ROW    format one CSV line into a RAM buffer, written out in ~8 KB blocks
 *   FRAME  write the pool buffer as the next record, give it back to free_q
 *   STOP   finish the header (record count), trim the log, close both files
 *
 * If power goes mid-run the log is still readable: the header says 0 records
 * and the viewer counts them from the file, stopping at the first one that
 * wasn't written in this run (the run tag). The CSV and the log size are saved
 * to the card every LOG_SYNC_MS, so at most that much is lost.
 */
#include "app.h"

#include "core_pins.h"                  /* millis(), micros(), pinMode(), digitalWriteFast() */

#include <SdFat.h>                      /* C++ library: the only reason this file is .cpp */
#include <stddef.h>
#include <stdio.h>
#include <string.h>

static SdFs   sd;
static bool   sd_ok;
static FsFile log_file, csv_file;
static bool   running;
static uint32_t records;                /* records written this run */
static uint32_t run_id;
static uint32_t run_start_ms;
static uint32_t last_sync_ms;

/* Header block in DTCM, padded to its full size on the card. */
static uint8_t header_block[RUNLOG_HEADER_BYTES] __attribute__((aligned(4)));

/* CSV text waits here and goes to the card in big writes. */
static char   csv_buf[8192];
static size_t csv_len;

bool log_init(void)
{
    /* FIFO_SDIO: the CPU moves the data. Simpler than DMA mode (no cache
     * maintenance) and fast enough for ~1.5 MB/s. */
    sd_ok = sd.begin(SdioConfig(FIFO_SDIO));
    return sd_ok;
}

/* run_0000, run_0001, ...: the first number with no .log and no .csv yet. */
static int next_run_number(void)
{
    char name[24];
    for (int i = 0; i < 10000; i++) {
        snprintf(name, sizeof name, "run_%04d.log", i);
        if (sd.exists(name)) continue;
        snprintf(name, sizeof name, "run_%04d.csv", i);
        if (!sd.exists(name)) return i;
    }
    return -1;
}

static void csv_flush(void)
{
    if (csv_len == 0) return;
    csv_file.write(csv_buf, csv_len);
    csv_len = 0;
}

static void csv_append(const char *text, size_t n)
{
    if (csv_len + n > sizeof csv_buf) csv_flush();
    if (n > sizeof csv_buf) return;
    memcpy(csv_buf + csv_len, text, n);
    csv_len += n;
}

/* The CSV column names and each row's values, both from CSV_COLUMNS (app.h). */
#define CSV_NAME(name)  #name,
#define CSV_VALUE(name) r->name,

static const char *const csv_names[] = { CSV_COLUMNS(CSV_NAME) };
#define CSV_NCOLS (sizeof csv_names / sizeof csv_names[0])

static void csv_write_header(void) {
    char line[256];
    size_t n = 0;
    for (size_t i = 0; i < CSV_NCOLS; i++)
        n += (size_t) snprintf(line + n, sizeof line - n - 1, "%s%s", i ? "," : "", csv_names[i]);
    line[n++] = '\n';
    csv_append(line, n);
}

static void csv_write_row(const csv_row_t *r) {
    const uint32_t v[CSV_NCOLS] = { CSV_COLUMNS(CSV_VALUE) };
    char line[256];
    size_t n = 0;
    for (size_t i = 0; i < CSV_NCOLS; i++)
        n += (size_t) snprintf(line + n, sizeof line - n - 1, "%s%lu", i ? "," : "", (unsigned long) v[i]);
    line[n++] = '\n';
    csv_append(line, n);
}

static void write_header(void)
{
    memset(header_block, 0, sizeof header_block);   /* padding to RUNLOG_HEADER_BYTES */
    runlog_header_t *h = (runlog_header_t *) header_block;
    /* In declaration order: C++ requires it. */
    *h = runlog_header_t{
        .magic           = RUNLOG_MAGIC,
        .version         = RUNLOG_VERSION,
        .header_bytes    = RUNLOG_HEADER_BYTES,
        .telemetry_bytes = RUNLOG_TELEMETRY_BYTES,
        .record_bytes    = sizeof(log_buf_t),
        .pixel_bytes     = Y_FRAME_BYTES,
        .width           = FRAME_WIDTH,
        .height          = FRAME_HEIGHT,
        .record_count    = running ? 0 : records,    /* 0 = still open */
        .start_ms        = run_start_ms,
        .params_bytes    = sizeof(line_params_t),
        .channel_count   = 0,                         /* metrics go to the CSV */
        .algo            = "none",
        .note            = {},                        /* written below */
        .channel         = {},                        /* no channels */
        .params          = line_params_default,
        .run_id          = run_id,
    };
    snprintf(h->note, sizeof h->note, "dragster firmware, %lu ms/frame logged",
             (unsigned long) (LOG_PERIOD_US / 1000));
    log_file.seekSet(0);
    log_file.write(header_block, sizeof header_block);
}

static void run_start(void)
{
    if (!sd_ok || running) return;
    const int n = next_run_number();
    if (n < 0) return;

    char name[24];
    snprintf(name, sizeof name, "run_%04d.log", n);
    if (!log_file.open(name, O_RDWR | O_CREAT | O_TRUNC)) return;
    /* Contiguous space up front: the card never has to look for free
     * clusters mid-run, which is what causes long write stalls. */
    log_file.preAllocate(LOG_PREALLOC_BYTES);

    snprintf(name, sizeof name, "run_%04d.csv", n);
    if (!csv_file.open(name, O_RDWR | O_CREAT | O_TRUNC)) {
        log_file.close();
        return;
    }

    run_id  = micros() ^ ((uint32_t) n << 16);      /* only needs to differ from the last run */
    run_start_ms = millis();
    records = 0;
    csv_len = 0;
    running = true;
    write_header();
    csv_write_header();
    last_sync_ms = millis();
    digitalWriteFast(STATUS_LED_PIN, 1);
    vision_set_logging(true);                        /* last: the run is ready for rows */
}

static void run_stop(void)
{
    if (!running) return;
    vision_set_logging(false);
    running = false;

    csv_flush();
    csv_file.close();

    write_header();                                  /* now with the record count */
    log_file.truncate(RUNLOG_HEADER_BYTES + (uint64_t) records * sizeof(log_buf_t));
    log_file.close();
    digitalWriteFast(STATUS_LED_PIN, 0);
}

static void write_frame(log_buf_t *buf)
{
    if (running) {
        buf->rec.magic   = RUNLOG_RECORD_MAGIC;
        buf->rec.seq     = records;
        buf->rec.run_tag = (uint16_t) (run_id & 0xFFFFu);
        log_file.seekSet(RUNLOG_HEADER_BYTES + (uint64_t) records * sizeof(log_buf_t));
        if (log_file.write(buf, sizeof *buf) == sizeof *buf) records++;
    }
    xQueueSend(free_q, &buf, 0);                     /* back to the pool, written or not */
}

void log_task(void *arg)
{
    (void) arg;
    pinMode(STATUS_LED_PIN, PIN_OUT);                /* LED on = logging */

    for (;;) {
        log_msg_t msg;
        xQueueReceive(log_q, &msg, portMAX_DELAY);

        switch (msg.kind) {
            case LOG_MSG_START: run_start();                 break;
            case LOG_MSG_STOP:  run_stop();                  break;
            case LOG_MSG_ROW:   if (running) csv_write_row(&msg.row); break;
            case LOG_MSG_FRAME: write_frame(msg.frame);      break;
        }

        /* Save the CSV text and the file sizes now and then, so a power cut
         * loses at most LOG_SYNC_MS. */
        if (running && millis() - last_sync_ms >= LOG_SYNC_MS) {
            csv_flush();
            csv_file.sync();
            log_file.sync();
            last_sync_ms = millis();
        }
    }
}
