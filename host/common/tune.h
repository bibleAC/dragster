/*
 * tune: per-algorithm detection parameters with a slider panel, and the
 * algorithm dropdown, for the viewer (host/view).
 *
 * Every algorithm has its own line_params_t, loaded at start from
 * params/<algo>.txt (one "name value" per line, only the knobs that
 * algorithm uses) and saved there with tune_save().
 */
#ifndef TUNE_H
#define TUNE_H

#include <SDL3/SDL.h>
#include <stdbool.h>

#include "linedet.h"

#define TUNE_MAX_ALGOS  16
#define TUNE_MAX_ROWS   64
#define TUNE_PARAMS_DIR "params"

typedef struct {
    int       knob;                     /* index into line_knobs[] */
    SDL_FRect row;                      /* whole row */
    SDL_FRect track;                    /* slider grab area */
} tune_hit_t;

typedef struct {
    int           n_algos;
    line_params_t params[TUNE_MAX_ALGOS];

    /* Panel state for the algorithm being tuned (set by tune_select). */
    int        algo;                    /* -1: nothing to tune */
    int        vis[TUNE_MAX_ROWS];      /* knobs that algorithm uses */
    int        n_vis;
    int        sel;                     /* index into vis[] */
    int        knob_sel;                /* index into line_knobs[], kept across algorithms */

    /* Mouse. */
    tune_hit_t hit[TUNE_MAX_ROWS];      /* rows drawn last frame */
    int        n_hit;
    int        drag_knob;               /* -1: not dragging */
    float      drag_x, drag_w;
} tune_t;

/* Defaults, then params.txt (old shared file) if present, then params/<algo>.txt. */
void tune_init(tune_t *t);
line_params_t *tune_params(tune_t *t, int algo);

/* The algorithm the panel works on (-1: none). Call once per frame before events. */
void tune_select(tune_t *t, int algo);

/* Mouse on the sliders always; keys (Up/Down select, - / + change, Backspace, X) only
 * if keys is true. Returns true if a parameter changed. */
bool tune_event(tune_t *t, SDL_Renderer *r, const SDL_Event *e, bool keys);

/* Knob rows from y down, at most max_rows lines (scrolls to keep the
 * selected knob visible). */
void tune_draw(tune_t *t, SDL_Renderer *r, float x, float x_right, float y, int max_rows);

/* params/<algo>.txt for the selected algorithm, and the full struct printed as C. */
bool tune_save(tune_t *t);

/* ---------- algorithm dropdown ---------- */

typedef struct {
    int         n_algos;
    const char *extra;                  /* label of one extra entry after the algorithms, or NULL */
    bool        open;
    int         hover;
    SDL_FRect   box;
    SDL_FRect   item[TUNE_MAX_ALGOS + 1];
} algo_menu_t;

/* Entries: 0..n_algos-1 the algorithms, n_algos the extra entry (if any). */
int  algo_menu_entries(const algo_menu_t *m);
/* Handles clicks on the box, the open list, the wheel over the box and
 * Up/Down/Enter/Esc while open. Updates *sel; returns true if the event was
 * used (the caller should not act on it). */
bool algo_menu_event(algo_menu_t *m, SDL_Renderer *r, const SDL_Event *e, int *sel);
/* The closed box at y, full width; returns the y below it. */
float algo_menu_draw_box(algo_menu_t *m, SDL_Renderer *r, float x, float x_right, float y,
                         int sel, SDL_Color name_color);
/* The open list, on top: call after everything else is drawn. */
void algo_menu_draw_list(algo_menu_t *m, SDL_Renderer *r, float x, float x_right, int sel);

#endif
