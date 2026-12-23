/*
 * runs: the run logs in a folder (runs/), newest first, and the dropdown the
 * viewer picks them from.
 *
 * runs_scan reads only each log's header and its first and last record, so
 * it stays quick with many long runs; the viewer rescans every time the list
 * is opened, so a log copied from the SD card shows up straight away.
 */
#ifndef RUNS_H
#define RUNS_H

#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stdint.h>
#include <time.h>

#include "runlog.h"

typedef struct {
    char     path[512];
    char     name[64];                  /* file name without .log */
    char     algo[RUNLOG_NAME_LEN];
    char     note[64];
    uint32_t frames;
    float    dur_s;
    time_t   mtime;
    bool     csv;                       /* a metrics CSV with the same name */
} run_info_t;

typedef struct {
    run_info_t *run;
    int         n;
} run_list_t;

/* *.log in dir that are run logs, newest file first. */
void runs_scan(run_list_t *l, const char *dir);
void runs_free(run_list_t *l);

/* ---------- dropdown ---------- */

/* What the list is open for. */
typedef enum { RUN_MENU_A, RUN_MENU_B } run_menu_for_t;

#define RUN_MENU_ROWS 40                /* most rows drawn at once; the wheel scrolls */

typedef struct {
    run_list_t     list;
    bool           open;
    run_menu_for_t for_;
    int            n_extra;             /* entries before the runs: A "live", B "none" */
    int            hover, first;        /* entry under the mouse, first entry drawn */
    SDL_FRect      box_a, box_b;        /* the closed boxes, set when drawn */
    SDL_FRect      area;                /* the open list */
    SDL_FRect      item[RUN_MENU_ROWS];
    int            rows;                /* rows drawn last time */
} run_menu_t;

/* Open the list (rescans runs/). current: path to mark, may be NULL. */
void run_menu_open(run_menu_t *m, run_menu_for_t for_, const char *current);

/* Handles the boxes, the open list and its keys. Returns true if the event
 * was used. When an entry is picked, *picked is set to its path (A: "" for
 * live, B: "" for none) and *picked_for to the list it came from. */
bool run_menu_event(run_menu_t *m, SDL_Renderer *r, const SDL_Event *e, bool b_allowed,
                    const char *a_path, const char *b_path,
                    const char **picked, run_menu_for_t *picked_for);

/* A closed box at y showing label, text and (may be NULL) right, a note
 * before the arrow; returns the y below it. */
float run_menu_draw_box(SDL_FRect *box, SDL_Renderer *r, float x, float x_right, float y,
                        const char *label, const char *text, SDL_Color text_color,
                        const char *right, bool open);
/* The open list, on top of everything: call last. live_port: label for the live entry. */
void run_menu_draw_list(run_menu_t *m, SDL_Renderer *r, float x, float x_right, float bottom,
                        const char *a_path, const char *b_path, const char *live_port);

#endif
