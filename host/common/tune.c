#include "tune.h"

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "ui.h"

#define PARAMS_LEGACY    "params.txt"
#define KNOB_NAME_CHARS  19             /* longest knob name: edge_max_width_frac */
#define KNOB_VALUE_CHARS 6

/* ---------- params files ---------- */

static void params_path(char *out, size_t size, const char *algo_name) {
    snprintf(out, size, "%s/%s.txt", TUNE_PARAMS_DIR, algo_name);
}

static int load_params(const char *path, line_params_t *p) {
    FILE *f = fopen(path, "r");
    if (f == NULL) return 0;
    char name[64];
    float v;
    int loaded = 0;
    while (fscanf(f, "%63s %f", name, &v) == 2) {
        for (int i = 0; i < line_knob_count; i++) {
            if (strcmp(name, line_knobs[i].name) == 0) {
                line_knob_set(p, &line_knobs[i], v);
                loaded++;
            }
        }
    }
    fclose(f);
    return loaded;
}

static bool save_params(const char *path, const char *algo_name, const line_params_t *p) {
    FILE *f = fopen(path, "w");
    if (f == NULL) {
        perror(path);
        return false;
    }
    for (int i = 0; i < line_knob_count; i++) {
        const line_knob_t *k = &line_knobs[i];
        if (!line_knob_used_by(k, algo_name)) continue;
        fprintf(f, "%s %.6g\n", k->name, (double) line_knob_get(p, k));
    }
    return fclose(f) == 0;
}

static void print_params_c(const char *algo_name, const line_params_t *p) {
    printf("const line_params_t line_params_%s = {\n", algo_name);
    for (int i = 0; i < line_knob_count; i++) {
        const line_knob_t *k = &line_knobs[i];
        const float v = line_knob_get(p, k);
        if (k->type == LINE_KNOB_INT) printf("    .%-20s = %d,\n", k->name, (int) v);
        else                          printf("    .%-20s = %.4ff,\n", k->name, (double) v);
    }
    printf("};\n");
    fflush(stdout);
}

void tune_init(tune_t *t) {
    memset(t, 0, sizeof *t);
    t->n_algos   = line_algo_count < TUNE_MAX_ALGOS ? line_algo_count : TUNE_MAX_ALGOS;
    t->algo      = -1;
    t->drag_knob = -1;
    for (int a = 0; a < t->n_algos; a++) {
        t->params[a] = line_params_default;
        load_params(PARAMS_LEGACY, &t->params[a]);
        char path[96];
        params_path(path, sizeof path, line_algos[a].name);
        const int n = load_params(path, &t->params[a]);
        if (n > 0) printf("loaded %d knobs from %s\n", n, path);
    }
}

line_params_t *tune_params(tune_t *t, int algo) {
    return &t->params[algo];
}

bool tune_save(tune_t *t) {
    if (t->algo < 0) return false;
    const char *name = line_algos[t->algo].name;
    if (mkdir(TUNE_PARAMS_DIR, S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH) != 0 && errno != EEXIST)
        perror(TUNE_PARAMS_DIR);
    char path[96];
    params_path(path, sizeof path, name);
    const bool ok = save_params(path, name, &t->params[t->algo]);
    if (ok) printf("saved %s\n", path);
    print_params_c(name, &t->params[t->algo]);
    return ok;
}

/* ---------- panel ---------- */

void tune_select(tune_t *t, int algo) {
    if (algo != t->algo) t->drag_knob = -1;
    t->algo  = algo;
    t->n_vis = 0;
    if (algo < 0) return;
    for (int i = 0; i < line_knob_count && t->n_vis < TUNE_MAX_ROWS; i++)
        if (line_knob_used_by(&line_knobs[i], line_algos[algo].name))
            t->vis[t->n_vis++] = i;
    t->sel = 0;
    for (int i = 0; i < t->n_vis; i++) if (t->vis[i] == t->knob_sel) t->sel = i;
    if (t->n_vis > 0) t->knob_sel = t->vis[t->sel];
}

static void select_knob(tune_t *t, int knob) {
    t->knob_sel = knob;
    for (int i = 0; i < t->n_vis; i++) if (t->vis[i] == knob) t->sel = i;
}

static const tune_hit_t *hit_at(const tune_t *t, float x, float y) {
    for (int i = 0; i < t->n_hit; i++)
        if (ui_in_rect(&t->hit[i].row, x, y)) return &t->hit[i];
    return NULL;
}

/* Knob value for a mouse x on a slider track, snapped to the knob's step. */
static float value_at(const line_knob_t *k, float track_x, float track_w, float mx) {
    float f = (mx - track_x) / track_w;
    if (f < 0.0f) f = 0.0f;
    if (f > 1.0f) f = 1.0f;
    const float v = k->min + f * (k->max - k->min);
    return k->min + roundf((v - k->min) / k->step) * k->step;
}

static void step_knob(line_params_t *p, const line_knob_t *k, float steps) {
    line_knob_set(p, k, line_knob_get(p, k) + steps * k->step);
}

static void reset_knob(line_params_t *p, const line_knob_t *k) {
    line_knob_set(p, k, line_knob_get(&line_params_default, k));
}

bool tune_event(tune_t *t, SDL_Renderer *r, const SDL_Event *e, bool keys) {
    if (e->type == SDL_EVENT_MOUSE_BUTTON_UP && e->button.button == SDL_BUTTON_LEFT)
        t->drag_knob = -1;
    if (t->algo < 0 || t->n_vis == 0) return false;
    line_params_t *p = &t->params[t->algo];

    switch (e->type) {
    case SDL_EVENT_MOUSE_BUTTON_DOWN: {
        const tune_hit_t *h = hit_at(t, e->button.x, e->button.y);
        if (h == NULL) return false;
        const line_knob_t *k = &line_knobs[h->knob];
        select_knob(t, h->knob);
        if (e->button.button == SDL_BUTTON_RIGHT) {
            reset_knob(p, k);
            return true;
        }
        if (e->button.button == SDL_BUTTON_LEFT && ui_in_rect(&h->track, e->button.x, e->button.y)) {
            t->drag_knob = h->knob;
            t->drag_x    = h->track.x + 8;
            t->drag_w    = h->track.w - 16;
            line_knob_set(p, k, value_at(k, t->drag_x, t->drag_w, e->button.x));
            return true;
        }
        return false;
    }
    case SDL_EVENT_MOUSE_MOTION:
        if (t->drag_knob < 0) return false;
        line_knob_set(p, &line_knobs[t->drag_knob], value_at(&line_knobs[t->drag_knob],
                                                              t->drag_x, t->drag_w, e->motion.x));
        return true;
    case SDL_EVENT_MOUSE_WHEEL: {
        float mx, my;
        ui_mouse(r, &mx, &my);
        const tune_hit_t *h = hit_at(t, mx, my);
        if (h == NULL || e->wheel.y == 0.0f) return false;
        const float mult = (SDL_GetModState() & SDL_KMOD_SHIFT) ? 10.0f : 1.0f;
        select_knob(t, h->knob);
        step_knob(p, &line_knobs[h->knob], (e->wheel.y > 0.0f ? 1.0f : -1.0f) * mult);
        return true;
    }
    case SDL_EVENT_KEY_DOWN: {
        if (!keys) return false;
        const SDL_Keycode key = e->key.key;
        const line_knob_t *k = &line_knobs[t->knob_sel];
        const float mult = (e->key.mod & SDL_KMOD_SHIFT) ? 10.0f : 1.0f;
        if (key == SDLK_UP)   { t->sel = (t->sel + t->n_vis - 1) % t->n_vis; t->knob_sel = t->vis[t->sel]; }
        if (key == SDLK_DOWN) { t->sel = (t->sel + 1) % t->n_vis;            t->knob_sel = t->vis[t->sel]; }
        if (key == SDLK_EQUALS || key == SDLK_PLUS || key == SDLK_KP_PLUS) { step_knob(p, k,  mult); return true; }
        if (key == SDLK_MINUS  || key == SDLK_KP_MINUS)                   { step_knob(p, k, -mult); return true; }
        if (key == SDLK_BACKSPACE) { reset_knob(p, k);       return true; }
        if (key == SDLK_X)         { *p = line_params_default; return true; }
        return false;
    }
    default:
        return false;
    }
}

static void format_knob(char *out, size_t size, const line_knob_t *k, float v) {
    if (strcmp(k->name, "polarity") == 0) {
        const int pol = (int) v;
        snprintf(out, size, "%s", pol == LINE_POL_DARK ? "dark" : pol == LINE_POL_LIGHT ? "light" : "auto");
    } else if (k->type == LINE_KNOB_INT) {
        snprintf(out, size, "%d", (int) v);
    } else {
        const int decimals = k->step >= 1.0f ? 0 : k->step >= 0.1f ? 1 : k->step >= 0.01f ? 2 : 3;
        snprintf(out, size, "%.*f", decimals, (double) v);
    }
}

static float knob_frac(const line_knob_t *k, float v) {
    if (k->max <= k->min) return 0.0f;
    const float f = (v - k->min) / (k->max - k->min);
    return f < 0.0f ? 0.0f : f > 1.0f ? 1.0f : f;
}

static void draw_slider(SDL_Renderer *r, SDL_FRect t, const line_knob_t *k, float v, float dv,
                        bool changed, bool active) {
    const float cy = t.y + t.h / 2.0f;
    const float hx = t.x + t.w * knob_frac(k, v);
    const float dx = t.x + t.w * knob_frac(k, dv);

    ui_fill(r, (SDL_FRect){ t.x, cy - 2, t.w, 4 }, UI_LINE);                               /* track */
    ui_fill(r, (SDL_FRect){ t.x, cy - 2, hx - t.x, 4 }, changed ? UI_AMBER : UI_TEAL);     /* filled part */
    ui_fill(r, (SDL_FRect){ dx - 1, cy - 6, 2, 12 }, UI_MUTED);                            /* default tick */
    ui_fill(r, (SDL_FRect){ hx - 3, cy - 7, 6, 14 }, active ? UI_AMBER_LIGHT : UI_TEXT);   /* handle */
}

void tune_draw(tune_t *t, SDL_Renderer *r, float x, float x_right, float y, int max_rows) {
    t->n_hit = 0;
    if (t->algo < 0 || max_rows < 1) return;
    const line_params_t *p = &t->params[t->algo];
    const bool more = t->n_vis > max_rows;
    const int  rows = more ? max_rows - 1 : t->n_vis;
    int first = 0;
    if (t->sel >= rows) first = t->sel - rows + 1;

    /* Columns: name | slider | value */
    const float track_x = x + UI_CHAR_W * KNOB_NAME_CHARS + 10;
    const float track_r = x_right - UI_CHAR_W * KNOB_VALUE_CHARS - 12;

    char val[32];
    for (int i = 0; i < rows && t->n_hit < TUNE_MAX_ROWS; i++) {
        const int vi = first + i;
        const line_knob_t *k = &line_knobs[t->vis[vi]];
        const float v  = line_knob_get(p, k);
        const float dv = line_knob_get(&line_params_default, k);
        const bool changed = fabsf(v - dv) > 0.5f * k->step;
        const float ry = y + UI_LINE_H * (float) i;
        const SDL_FRect row = { x - 6, ry - 3, x_right - x + 12, UI_LINE_H };

        if (vi == t->sel) {
            ui_fill(r, row, UI_HOVER);
            ui_fill(r, (SDL_FRect){ row.x, row.y, 3, row.h }, UI_AMBER);
        }
        const SDL_Color c = changed ? UI_AMBER : UI_TEXT;
        format_knob(val, sizeof val, k, v);
        ui_text(r, x, ry, c, k->name);
        ui_text_right(r, x_right, ry, c, val);

        const SDL_FRect track = { track_x, row.y, track_r - track_x, row.h };
        draw_slider(r, track, k, v, dv, changed, t->vis[vi] == t->drag_knob);
        /* Grab area reaches a little past both ends so 0 and max are easy to hit. */
        t->hit[t->n_hit++] = (tune_hit_t){
            .knob = t->vis[vi], .row = row,
            .track = { track.x - 8, track.y, track.w + 16, track.h },
        };
    }
    if (more) {
        char line[48];
        snprintf(line, sizeof line, "%d-%d of %d", first + 1, first + rows, t->n_vis);
        ui_text(r, x, y + UI_LINE_H * (float) rows, UI_FAINT, line);
    }
}

/* ---------- algorithm dropdown ---------- */

int algo_menu_entries(const algo_menu_t *m) {
    return m->n_algos + (m->extra != NULL ? 1 : 0);
}

bool algo_menu_event(algo_menu_t *m, SDL_Renderer *r, const SDL_Event *e, int *sel) {
    const int n = algo_menu_entries(m);
    if (m->open) {
        if (e->type == SDL_EVENT_MOUSE_MOTION) {
            for (int i = 0; i < n; i++)
                if (ui_in_rect(&m->item[i], e->motion.x, e->motion.y)) m->hover = i;
            return true;
        }
        if (e->type == SDL_EVENT_MOUSE_BUTTON_DOWN) {
            for (int i = 0; i < n; i++)
                if (ui_in_rect(&m->item[i], e->button.x, e->button.y)) *sel = i;
            m->open = false;
            return true;
        }
        if (e->type == SDL_EVENT_MOUSE_WHEEL) return true;
        if (e->type == SDL_EVENT_KEY_DOWN) {
            const SDL_Keycode k = e->key.key;
            if (k == SDLK_UP)   { m->hover = (m->hover + n - 1) % n; return true; }
            if (k == SDLK_DOWN) { m->hover = (m->hover + 1) % n;     return true; }
            if (k == SDLK_RETURN || k == SDLK_KP_ENTER) { *sel = m->hover; m->open = false; return true; }
            if (k == SDLK_ESCAPE) { m->open = false; return true; }
        }
        return false;
    }
    if (e->type == SDL_EVENT_MOUSE_BUTTON_DOWN && e->button.button == SDL_BUTTON_LEFT &&
        ui_in_rect(&m->box, e->button.x, e->button.y)) {
        m->open  = true;
        m->hover = *sel;
        return true;
    }
    if (e->type == SDL_EVENT_MOUSE_WHEEL && e->wheel.y != 0.0f) {
        float mx, my;
        ui_mouse(r, &mx, &my);
        if (ui_in_rect(&m->box, mx, my)) {
            *sel = (*sel + (e->wheel.y < 0.0f ? 1 : n - 1)) % n;
            return true;
        }
    }
    return false;
}

static const char *entry_name(const algo_menu_t *m, int i) {
    return i < m->n_algos ? line_algos[i].name : m->extra;
}

float algo_menu_draw_box(algo_menu_t *m, SDL_Renderer *r, float x, float x_right, float y,
                         int sel, SDL_Color name_color) {
    m->box = (SDL_FRect){ x - 6, y - 4, x_right - x + 12, UI_LINE_H + 6 };
    ui_fill(r, m->box, m->open ? UI_HOVER : UI_RAISED);
    ui_frame(r, m->box, m->open ? UI_AMBER : UI_LINE);
    if (sel < m->n_algos) {
        char line[32];
        ui_text(r, x, y, name_color, line_algos[sel].name);
        snprintf(line, sizeof line, "%d / %d", sel + 1, m->n_algos);
        ui_text_right(r, x_right - 22, y, UI_MUTED, line);
    } else {
        ui_text(r, x, y, UI_TEXT, entry_name(m, sel));
    }
    ui_arrow_down(r, x_right - 6, y + UI_LINE_H / 2.0f - 2, 10, UI_TEXT);
    return y + UI_LINE_H + 8;
}

void algo_menu_draw_list(algo_menu_t *m, SDL_Renderer *r, float x, float x_right, int sel) {
    if (!m->open) return;
    const int n = algo_menu_entries(m);
    const float ih = UI_LINE_H + 4;
    const SDL_FRect list = { m->box.x, m->box.y + m->box.h, m->box.w, ih * (float) n + 4 };
    ui_fill(r, list, UI_SURFACE_LOW);
    ui_frame(r, list, UI_LINE);
    char line[16];
    for (int i = 0; i < n; i++) {
        m->item[i] = (SDL_FRect){ list.x + 1, list.y + 2 + ih * (float) i, list.w - 2, ih };
        if (i == m->hover) ui_fill(r, m->item[i], UI_HOVER);
        const float ty = m->item[i].y + 3;
        if (i < m->n_algos) {
            ui_text(r, x, ty, ui_algo_color(i), entry_name(m, i));
            snprintf(line, sizeof line, "%d", i + 1);
            ui_text_right(r, x_right - 22, ty, UI_FAINT, line);
        } else {
            ui_text(r, x, ty, UI_TEXT, entry_name(m, i));
        }
        if (i == sel) ui_text_right(r, x_right, ty, UI_AMBER, "*");
    }
}
