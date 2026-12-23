/*
 * csv: the robot's metrics file. Whatever the firmware decides to track goes
 * in a CSV next to the run log (run_0007.log + run_0007.csv), one row per
 * frame, and the viewer plots every column it finds:
 *
 *   seq,t_us,steer,motor_l,motor_r,battery     <- header: the metric names
 *   0,4210335,0.12,140,128,7.91
 *   1,4217280,0.10,141,130,7.91
 *
 * - The separator is detected from the header: ',', ';' or tab.
 * - Lines starting with '#' and empty lines are skipped.
 * - Empty fields, "nan" or text that isn't a number read as "no value".
 * - A key column, if present, ties each row to a frame of the log:
 *     seq / record / frame_idx   the record number in the log (0, 1, 2...)
 *     t_us / micros / time_us    micros(), matched to the frame's t_us
 *     t_ms / millis / time_ms    millis(), matched to the frame's t_us / 1000
 *   Without one, row i belongs to record i.
 */
#ifndef CSV_H
#define CSV_H

#include <stdbool.h>

#define CSV_NAME_LEN 32

typedef enum { CSV_KEY_NONE, CSV_KEY_SEQ, CSV_KEY_US, CSV_KEY_MS } csv_key_t;

typedef struct {
    int        cols, rows;
    char     (*name)[CSV_NAME_LEN];     /* cols names */
    float     *v;                       /* rows * cols values, NAN = none */
    double    *key;                     /* rows values of the key column (doubles: micros don't fit a float) */
    int        key_col;                 /* -1: none */
    csv_key_t  key_kind;
} csv_t;

bool  csv_load(csv_t *c, const char *path);
void  csv_free(csv_t *c);
float csv_get(const csv_t *c, int row, int col);

#endif
