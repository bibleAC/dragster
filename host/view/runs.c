#define _POSIX_C_SOURCE 200809L         /* fseeko / ftello, localtime_r */

#include "runs.h"

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#include "ui.h"

/* ---------- list ---------- */

static bool ends_with(const char *s, const char *suffix) {
    const size_t n = strlen(s), m = strlen(suffix);
    return n >= m && SDL_strcasecmp(s + n - m, suffix) == 0;
}

/* Header and first/last record of one log; false if it isn't a run log. */
static bool read_info(run_info_t *ri) {
    FILE *f = fopen(ri->path, "rb");
    if (f == NULL) return false;
    static uint8_t block[RUNLOG_HEADER_BYTES];
    runlog_header_t h;
    bool ok = fread(block, sizeof block, 1, f) == 1;
    memcpy(&h, block, sizeof h);
    ok = ok && h.magic == RUNLOG_MAGIC && h.version == RUNLOG_VERSION && h.record_bytes >= sizeof(runlog_record_t);
    if (ok) {
        snprintf(ri->algo, sizeof ri->algo, "%.*s", RUNLOG_NAME_LEN - 1, h.algo);
        snprintf(ri->note, sizeof ri->note, "%.*s", (int) sizeof h.note - 1, h.note);
        ok = fseeko(f, 0, SEEK_END) == 0;
    }
    if (ok) {
        const off_t size = ftello(f);
        uint64_t n = size > (off_t) h.header_bytes ? ((uint64_t) size - h.header_bytes) / h.record_bytes : 0;
        if (h.record_count != 0 && h.record_count < n) n = h.record_count;
        ri->frames = (uint32_t) n;
        runlog_record_t first, last;
        if (n > 0 &&
            fseeko(f, (off_t) runlog_record_offset(&h, 0), SEEK_SET) == 0 && fread(&first, sizeof first, 1, f) == 1 &&
            fseeko(f, (off_t) runlog_record_offset(&h, (uint32_t) n - 1), SEEK_SET) == 0 && fread(&last, sizeof last, 1, f) == 1)
            ri->dur_s = (float) (last.t_us - first.t_us) / 1e6f;
    }
    fclose(f);
    return ok;
}

static int newest_first(const void *a, const void *b) {
    const run_info_t *x = a, *y = b;
    if (x->mtime != y->mtime) return x->mtime < y->mtime ? 1 : -1;
    return strcmp(y->name, x->name);
}

void runs_scan(run_list_t *l, const char *dir) {
    runs_free(l);
    DIR *d = opendir(dir);
    if (d == NULL) return;
    int cap = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (!ends_with(de->d_name, ".log")) continue;
        if (l->n == cap) {
            cap = cap ? cap * 2 : 32;
            run_info_t *grown = realloc(l->run, (size_t) cap * sizeof *grown);
            if (grown == NULL) break;
            l->run = grown;
        }
        run_info_t *ri = &l->run[l->n];
        memset(ri, 0, sizeof *ri);
        snprintf(ri->path, sizeof ri->path, "%s/%s", dir, de->d_name);
        const size_t stem = strlen(de->d_name) - 4;
        snprintf(ri->name, sizeof ri->name, "%.*s", (int) stem, de->d_name);
        struct stat st;
        if (stat(ri->path, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        ri->mtime = st.st_mtime;
        char csv[530];
        snprintf(csv, sizeof csv, "%.*s.csv", (int) (strlen(ri->path) - 4), ri->path);
        ri->csv = stat(csv, &st) == 0;
        if (read_info(ri)) l->n++;
    }
    closedir(d);
    if (l->n > 1) qsort(l->run, (size_t) l->n, sizeof *l->run, newest_first);
}

void runs_free(run_list_t *l) {
    free(l->run);
    l->run = NULL;
    l->n = 0;
}

/* ---------- dropdown ---------- */

static int entries(const run_menu_t *m) { return m->n_extra + m->list.n; }

/* Same file? Paths may be spelled differently ("runs/x.log", "./runs/x.log"). */
static bool same_file(const char *a, const char *b) {
    if (a == NULL || b == NULL || a[0] == '\0' || b[0] == '\0') return false;
    struct stat sa, sb;
    if (stat(a, &sa) != 0 || stat(b, &sb) != 0) return strcmp(a, b) == 0;
    return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
}

void run_menu_open(run_menu_t *m, run_menu_for_t for_, const char *current) {
    runs_scan(&m->list, "runs");
    m->open = true;
    m->for_ = for_;
    m->n_extra = 1;                     /* A: live, B: none */
    m->hover = 0;
    for (int i = 0; i < m->list.n; i++)
        if (same_file(m->list.run[i].path, current)) m->hover = m->n_extra + i;
    m->first = m->hover - RUN_MENU_ROWS / 2;
    if (m->first < 0) m->first = 0;
}

static const char *entry_path(const run_menu_t *m, int i) {
    return i < m->n_extra ? "" : m->list.run[i - m->n_extra].path;
}

bool run_menu_event(run_menu_t *m, SDL_Renderer *r, const SDL_Event *e, bool b_allowed,
                    const char *a_path, const char *b_path,
                    const char **picked, run_menu_for_t *picked_for) {
    *picked = NULL;
    const int n = entries(m);
    if (m->open) {
        const int rows = m->rows > 0 ? m->rows : 1;
        switch (e->type) {
        case SDL_EVENT_MOUSE_MOTION:
            for (int i = 0; i < m->rows; i++)
                if (ui_in_rect(&m->item[i], e->motion.x, e->motion.y)) m->hover = m->first + i;
            return true;
        case SDL_EVENT_MOUSE_BUTTON_DOWN:
            if (e->button.button == SDL_BUTTON_LEFT)
                for (int i = 0; i < m->rows; i++)
                    if (ui_in_rect(&m->item[i], e->button.x, e->button.y)) {
                        *picked = entry_path(m, m->first + i);
                        *picked_for = m->for_;
                    }
            m->open = false;
            return true;
        case SDL_EVENT_MOUSE_WHEEL:
            m->first += e->wheel.y < 0.0f ? 3 : -3;
            if (m->first > n - rows) m->first = n - rows;
            if (m->first < 0) m->first = 0;
            return true;
        case SDL_EVENT_MOUSE_BUTTON_UP:
        case SDL_EVENT_TEXT_INPUT:
            return true;
        case SDL_EVENT_KEY_DOWN: {
            const SDL_Keycode k = e->key.key;
            if (k == SDLK_UP)       m->hover = (m->hover + n - 1) % n;
            if (k == SDLK_DOWN)     m->hover = (m->hover + 1) % n;
            if (k == SDLK_PAGEUP)   m->hover = SDL_max(0, m->hover - rows);
            if (k == SDLK_PAGEDOWN) m->hover = SDL_min(n - 1, m->hover + rows);
            if (k == SDLK_HOME)     m->hover = 0;
            if (k == SDLK_END)      m->hover = n - 1;
            if (k == SDLK_RETURN || k == SDLK_KP_ENTER) {
                *picked = entry_path(m, m->hover);
                *picked_for = m->for_;
                m->open = false;
            }
            if (k == SDLK_ESCAPE || k == SDLK_O || k == SDLK_B) m->open = false;
            /* keep the hovered row in view */
            if (m->hover < m->first) m->first = m->hover;
            if (m->hover >= m->first + rows) m->first = m->hover - rows + 1;
            return true;
        }
        default:
            return false;
        }
    }
    if (e->type == SDL_EVENT_MOUSE_BUTTON_DOWN && e->button.button == SDL_BUTTON_LEFT) {
        if (ui_in_rect(&m->box_a, e->button.x, e->button.y)) {
            run_menu_open(m, RUN_MENU_A, a_path);
            return true;
        }
        if (b_allowed && ui_in_rect(&m->box_b, e->button.x, e->button.y)) {
            run_menu_open(m, RUN_MENU_B, b_path);
            return true;
        }
    }
    (void) r;
    return false;
}

float run_menu_draw_box(SDL_FRect *box, SDL_Renderer *r, float x, float x_right, float y,
                        const char *label, const char *text, SDL_Color text_color,
                        const char *right, bool open) {
    *box = (SDL_FRect){ x - 6, y - 4, x_right - x + 12, UI_LINE_H + 6 };
    ui_fill(r, *box, open ? UI_HOVER : UI_RAISED);
    ui_frame(r, *box, open ? UI_AMBER : UI_LINE);
    const float lw = ui_text_width("A ");
    ui_text(r, x, y, UI_FAINT, label);
    float rw = 0;
    if (right != NULL) {
        ui_text_right(r, x_right - 22, y, UI_MUTED, right);
        rw = ui_text_width(right) + 12;
    }
    const int max_chars = (int) ((x_right - 22 - x - lw - rw) / UI_CHAR_W);
    char line[128];
    snprintf(line, sizeof line, "%.*s", max_chars, text);
    ui_text(r, x + lw, y, text_color, line);
    ui_arrow_down(r, x_right - 6, y + UI_LINE_H / 2.0f - 2, 10, UI_TEXT);
    return y + UI_LINE_H + 8;
}

/* "12-11 23:05" */
static void format_time(char *out, size_t size, time_t t) {
    struct tm tm;
    localtime_r(&t, &tm);
    strftime(out, size, "%m-%d %H:%M", &tm);
}

void run_menu_draw_list(run_menu_t *m, SDL_Renderer *r, float x, float x_right, float bottom,
                        const char *a_path, const char *b_path, const char *live_port) {
    if (!m->open) return;
    const SDL_FRect *box = m->for_ == RUN_MENU_A ? &m->box_a : &m->box_b;
    const float ih = UI_LINE_H + 4;
    const int n = entries(m);
    const float top = box->y + box->h;
    int rows = (int) ((bottom - top - 8 - 2 * UI_LINE_H) / ih);   /* room for the details line */
    rows = SDL_max(1, SDL_min(SDL_min(rows, n), RUN_MENU_ROWS));
    if (m->first > n - rows) m->first = n - rows;
    if (m->first < 0) m->first = 0;
    m->rows = rows;

    m->area = (SDL_FRect){ box->x, top, box->w, ih * (float) rows + 8 + UI_LINE_H * 2 };
    ui_fill(r, m->area, UI_SURFACE_LOW);
    ui_frame(r, m->area, UI_LINE);

    char line[160], right[64];
    const char *current = m->for_ == RUN_MENU_A ? a_path : b_path;
    for (int row = 0; row < rows; row++) {
        const int i = m->first + row;
        m->item[row] = (SDL_FRect){ m->area.x + 1, m->area.y + 2 + ih * (float) row, m->area.w - 2, ih };
        if (i == m->hover) ui_fill(r, m->item[row], UI_HOVER);
        const float ty = m->item[row].y + 3;
        if (i < m->n_extra) {
            if (m->for_ == RUN_MENU_A) snprintf(line, sizeof line, "live  %s", live_port);
            else                       snprintf(line, sizeof line, "none");
            const bool cur = current == NULL || current[0] == '\0';
            ui_text(r, x, ty, UI_MUTED, line);
            if (cur) ui_text_right(r, x_right, ty, UI_AMBER, "*");
            continue;
        }
        const run_info_t *ri = &m->list.run[i - m->n_extra];
        snprintf(right, sizeof right, "%6.1f s  %-10.10s", (double) ri->dur_s, ri->algo[0] ? ri->algo : "?");
        const float rw = ui_text_width(right) + 14;
        const int max_chars = (int) ((x_right - x - rw) / UI_CHAR_W) - 1;
        snprintf(line, sizeof line, "%.*s", max_chars, ri->name);
        ui_text(r, x, ty, UI_TEXT, line);
        ui_text_right(r, x_right - 14, ty, UI_MUTED, right);
        if (same_file(ri->path, current)) ui_text_right(r, x_right, ty, UI_AMBER, "*");
    }

    /* Details of the hovered run. */
    const float dy = m->area.y + 6 + ih * (float) rows;
    ui_line(r, m->area.x + 4, dy - 2, m->area.x + m->area.w - 4, dy - 2, UI_LINE_SOFT);
    if (n == m->n_extra) {
        ui_text(r, x, dy + 2, UI_FAINT, "no run logs in runs/");
    } else if (m->hover >= m->n_extra && m->hover < n) {
        const run_info_t *ri = &m->list.run[m->hover - m->n_extra];
        char when[32];
        format_time(when, sizeof when, ri->mtime);
        snprintf(line, sizeof line, "%u frames  %s%s", ri->frames, when, ri->csv ? "  + csv" : "");
        ui_text(r, x, dy + 2, UI_MUTED, line);
        const int max_chars = (int) ((x_right - x) / UI_CHAR_W);
        snprintf(line, sizeof line, "%.*s", max_chars, ri->note[0] ? ri->note : "(no note)");
        ui_text(r, x, dy + 2 + UI_LINE_H, UI_FAINT, line);
    } else {
        snprintf(line, sizeof line, "%d runs, newest first", m->list.n);
        ui_text(r, x, dy + 2, UI_FAINT, line);
    }
}
