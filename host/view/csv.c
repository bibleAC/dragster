#define _POSIX_C_SOURCE 200809L         /* getline, strcasecmp */

#include "csv.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define MAX_COLS 256

/* The separator that splits the header into the most fields. */
static char detect_sep(const char *line) {
    const char seps[] = { ',', ';', '\t' };
    char best = ',';
    int best_n = 0;
    for (size_t s = 0; s < sizeof seps; s++) {
        int n = 0;
        for (const char *p = line; *p; p++) n += *p == seps[s];
        if (n > best_n) { best_n = n; best = seps[s]; }
    }
    return best;
}

/* Next field of line (modified in place): trims spaces and quotes. */
static char *next_field(char **cursor, char sep) {
    char *p = *cursor;
    if (p == NULL) return NULL;
    char *end = strchr(p, sep);
    if (end) { *end = '\0'; *cursor = end + 1; }
    else     *cursor = NULL;
    while (isspace((unsigned char) *p)) p++;
    size_t n = strlen(p);
    while (n > 0 && isspace((unsigned char) p[n - 1])) p[--n] = '\0';
    if (n >= 2 && (p[0] == '"' || p[0] == '\'') && p[n - 1] == p[0]) { p[n - 1] = '\0'; p++; }
    return p;
}

static bool skip_line(const char *line) {
    while (isspace((unsigned char) *line)) line++;
    return *line == '\0' || *line == '#';
}

static csv_key_t key_kind(const char *name) {
    static const char *const seq[] = { "seq", "record", "frame_idx", "index" };
    static const char *const us[]  = { "t_us", "micros", "time_us" };
    static const char *const ms[]  = { "t_ms", "millis", "time_ms" };
    for (size_t i = 0; i < sizeof seq / sizeof seq[0]; i++) if (strcasecmp(name, seq[i]) == 0) return CSV_KEY_SEQ;
    for (size_t i = 0; i < sizeof us / sizeof us[0]; i++)   if (strcasecmp(name, us[i]) == 0)  return CSV_KEY_US;
    for (size_t i = 0; i < sizeof ms / sizeof ms[0]; i++)   if (strcasecmp(name, ms[i]) == 0)  return CSV_KEY_MS;
    return CSV_KEY_NONE;
}

bool csv_load(csv_t *c, const char *path) {
    memset(c, 0, sizeof *c);
    c->key_col = -1;
    FILE *f = fopen(path, "r");
    if (f == NULL) return false;

    char *line = NULL;
    size_t cap = 0;
    char sep = ',';
    bool ok = false;

    /* Header: the first line that isn't empty or a comment. */
    while (getline(&line, &cap, f) != -1) {
        line[strcspn(line, "\r\n")] = '\0';
        if (skip_line(line)) continue;
        sep = detect_sep(line);
        c->name = calloc(MAX_COLS, sizeof *c->name);
        if (c->name == NULL) break;
        char *cursor = line, *field;
        while ((field = next_field(&cursor, sep)) != NULL && c->cols < MAX_COLS) {
            snprintf(c->name[c->cols], CSV_NAME_LEN, "%s", field[0] ? field : "?");
            if (c->key_col < 0 && key_kind(field) != CSV_KEY_NONE) {
                c->key_col  = c->cols;
                c->key_kind = key_kind(field);
            }
            c->cols++;
        }
        ok = c->cols > 0;
        break;
    }

    /* Rows. */
    int row_cap = 0;
    while (ok && getline(&line, &cap, f) != -1) {
        line[strcspn(line, "\r\n")] = '\0';
        if (skip_line(line)) continue;
        if (c->rows == row_cap) {
            row_cap = row_cap ? row_cap * 2 : 1024;
            float *v = realloc(c->v, (size_t) row_cap * (size_t) c->cols * sizeof *v);
            double *k = realloc(c->key, (size_t) row_cap * sizeof *k);
            if (v) c->v = v;
            if (k) c->key = k;
            if (v == NULL || k == NULL) { ok = false; break; }
        }
        float *row = c->v + (size_t) c->rows * (size_t) c->cols;
        char *cursor = line, *field;
        double key = NAN;
        for (int col = 0; col < c->cols; col++) {
            row[col] = NAN;
            if ((field = next_field(&cursor, sep)) == NULL) continue;
            char *end;
            const double d = strtod(field, &end);
            if (end != field && *end == '\0') {
                row[col] = (float) d;
                if (col == c->key_col) key = d;
            }
        }
        c->key[c->rows] = key;
        c->rows++;
    }
    free(line);
    fclose(f);
    if (!ok) {
        fprintf(stderr, "%s: could not read the CSV\n", path);
        csv_free(c);
        return false;
    }
    return true;
}

void csv_free(csv_t *c) {
    free(c->name);
    free(c->v);
    free(c->key);
    memset(c, 0, sizeof *c);
    c->key_col = -1;
}

float csv_get(const csv_t *c, int row, int col) {
    if (row < 0 || row >= c->rows || col < 0 || col >= c->cols) return NAN;
    return c->v[(size_t) row * (size_t) c->cols + (size_t) col];
}
