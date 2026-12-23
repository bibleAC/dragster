#define _POSIX_C_SOURCE 200809L         /* popen / pclose for fc-match */

#include "ui.h"

#include <SDL3_ttf/SDL_ttf.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---------- MERIDIAN palette ---------- */

#define HEX(v) { (uint8_t) ((v) >> 16), (uint8_t) ((v) >> 8), (uint8_t) (v), 255 }

const SDL_Color UI_DESK        = HEX(0x171613);
const SDL_Color UI_SURFACE     = HEX(0x211f1b);
const SDL_Color UI_SURFACE_LOW = HEX(0x1b1a16);
const SDL_Color UI_RAISED      = HEX(0x2a2722);
const SDL_Color UI_HOVER       = HEX(0x34302a);
const SDL_Color UI_LINE        = HEX(0x3a362f);
const SDL_Color UI_LINE_SOFT   = HEX(0x2f2c26);
const SDL_Color UI_TEXT        = HEX(0xe8e0cc);
const SDL_Color UI_MUTED       = HEX(0x9a917e);
const SDL_Color UI_FAINT       = HEX(0x6b6455);
const SDL_Color UI_AMBER       = HEX(0xf2a93b);
const SDL_Color UI_AMBER_LIGHT = HEX(0xffc56b);
const SDL_Color UI_ORANGE      = HEX(0xe8612c);
const SDL_Color UI_TEAL        = HEX(0x5fa39c);
const SDL_Color UI_GREEN       = HEX(0x8fd69b);
const SDL_Color UI_RED         = HEX(0xd0533a);
const SDL_Color UI_BLUE        = HEX(0x6f9fc0);
const SDL_Color UI_CYAN        = HEX(0x8ccbe0);
const SDL_Color UI_BAR         = HEX(0xe6dfcd);
const SDL_Color UI_BAR_TEXT    = HEX(0x2a2620);
const SDL_Color UI_BAR_MUTED   = HEX(0x6b6352);

/* Algorithm colours: the terminal palette's accents, easy to tell apart on grey. */
const SDL_Color UI_ALGO_COLORS[] = {
    HEX(0xf2a93b), HEX(0x8fd69b), HEX(0x6f9fc0), HEX(0xd2a8d6),
    HEX(0x7cc2ba), HEX(0xd0533a), HEX(0xffc56b), HEX(0x8ccbe0),
};
const int UI_N_ALGO_COLORS = (int) (sizeof UI_ALGO_COLORS / sizeof UI_ALGO_COLORS[0]);

SDL_Color ui_algo_color(int algo) {
    return UI_ALGO_COLORS[(algo < 0 ? 0 : algo) % UI_N_ALGO_COLORS];
}

/* ---------- fonts ---------- */

#define FIRST_GLYPH ' '
#define LAST_GLYPH  '~'
#define N_GLYPHS    (LAST_GLYPH - FIRST_GLYPH + 1)
#define DEBUG_SCALE 1.5f                /* SDL debug font fallback */

typedef struct {
    SDL_Texture *tex;                   /* NULL: use the debug font */
    SDL_FRect    glyph[N_GLYPHS];       /* where each character is in tex */
    float        height;
} font_t;

enum { FONT_MONO, FONT_DISPLAY, N_FONTS };

static font_t fonts[N_FONTS];
static bool   ttf_up;

float ui_char_w = 8.0f * DEBUG_SCALE;
float ui_line_h = 18.0f;

/* File of the font fontconfig picks for a family name (may be a substitute). */
static bool find_font(const char *family, char *path, size_t size, char *found, size_t found_size) {
    char cmd[256];
    snprintf(cmd, sizeof cmd, "fc-match -f '%%{family[0]}\\n%%{file}' '%s' 2>/dev/null", family);
    FILE *p = popen(cmd, "r");
    if (p == NULL) return false;
    const bool ok = fgets(found, (int) found_size, p) != NULL && fgets(path, (int) size, p) != NULL;
    pclose(p);
    if (!ok) return false;
    found[strcspn(found, "\n")] = '\0';
    path[strcspn(path, "\n")] = '\0';
    return path[0] != '\0';
}

/* Render printable ASCII once, side by side, into one texture. */
static bool build_atlas(SDL_Renderer *r, font_t *f, const char *family, float px) {
    char path[512], found[128];
    if (!find_font(family, path, sizeof path, found, sizeof found)) {
        SDL_Log("ui: no font found for \"%s\" (fc-match failed)", family);
        return false;
    }
    if (SDL_strncasecmp(found, family, 6) != 0)
        SDL_Log("ui: \"%s\" not installed, using \"%s\"", family, found);

    TTF_Font *font = TTF_OpenFont(path, px);
    if (font == NULL) {
        SDL_Log("ui: %s: %s", path, SDL_GetError());
        return false;
    }
    TTF_SetFontHinting(font, TTF_HINTING_LIGHT);

    const SDL_Color white = { 255, 255, 255, 255 };
    SDL_Surface *glyph[N_GLYPHS] = {0};
    int total_w = 0, h = TTF_GetFontHeight(font);
    bool ok = true;
    for (int i = 0; i < N_GLYPHS && ok; i++) {
        const char ch = (char) (FIRST_GLYPH + i);
        int adv = 0;
        if (!TTF_GetGlyphMetrics(font, (Uint32) ch, NULL, NULL, NULL, NULL, &adv)) adv = h / 2;
        if (ch != ' ') {
            glyph[i] = TTF_RenderText_Blended(font, &ch, 1, white);
            if (glyph[i] == NULL) ok = false;
        }
        const int w = glyph[i] ? glyph[i]->w : adv;
        f->glyph[i] = (SDL_FRect){ (float) total_w, 0, (float) w, (float) h };
        total_w += w + 1;
        if (glyph[i] && glyph[i]->h > h) h = glyph[i]->h;
    }

    SDL_Surface *atlas = ok ? SDL_CreateSurface(total_w, h, SDL_PIXELFORMAT_RGBA32) : NULL;
    if (atlas != NULL) {
        SDL_FillSurfaceRect(atlas, NULL, SDL_MapSurfaceRGBA(atlas, 255, 255, 255, 0));
        for (int i = 0; i < N_GLYPHS; i++) {
            if (glyph[i] == NULL) continue;
            SDL_SetSurfaceBlendMode(glyph[i], SDL_BLENDMODE_NONE);   /* copy alpha as is */
            SDL_Rect dst = { (int) f->glyph[i].x, 0, glyph[i]->w, glyph[i]->h };
            SDL_BlitSurface(glyph[i], NULL, atlas, &dst);
        }
        f->tex = SDL_CreateTextureFromSurface(r, atlas);
        if (f->tex) SDL_SetTextureBlendMode(f->tex, SDL_BLENDMODE_BLEND);
        SDL_DestroySurface(atlas);
    }
    for (int i = 0; i < N_GLYPHS; i++) SDL_DestroySurface(glyph[i]);
    TTF_CloseFont(font);

    if (f->tex == NULL) {
        SDL_Log("ui: could not build the glyph atlas for %s: %s", family, SDL_GetError());
        return false;
    }
    f->height = (float) h;
    return true;
}

bool ui_init(SDL_Renderer *r) {
    if (!TTF_Init()) {
        SDL_Log("ui: TTF_Init: %s (using the debug font)", SDL_GetError());
        return true;
    }
    ttf_up = true;
    build_atlas(r, &fonts[FONT_MONO], "MartianMono Nerd Font", UI_MONO_PX);
    build_atlas(r, &fonts[FONT_DISPLAY], "Oxanium", UI_DISPLAY_PX);    /* headings fall back to mono */

    if (fonts[FONT_MONO].tex != NULL) {
        ui_char_w = fonts[FONT_MONO].glyph['M' - FIRST_GLYPH].w;
        ui_line_h = SDL_ceilf(fonts[FONT_MONO].height) + 2.0f;
    }
    return true;
}

void ui_quit(void) {
    for (int i = 0; i < N_FONTS; i++) {
        if (fonts[i].tex) SDL_DestroyTexture(fonts[i].tex);
        fonts[i] = (font_t){0};
    }
    if (ttf_up) TTF_Quit();
    ttf_up = false;
}

/* ---------- text and layout ---------- */

static float font_width(const font_t *f, const char *str) {
    if (f->tex == NULL) return 8.0f * DEBUG_SCALE * (float) strlen(str);
    float w = 0;
    for (const char *p = str; *p; p++) {
        const int i = (unsigned char) *p - FIRST_GLYPH;
        w += (i >= 0 && i < N_GLYPHS) ? f->glyph[i].w : f->glyph['?' - FIRST_GLYPH].w;
    }
    return w;
}

static void font_draw(SDL_Renderer *r, const font_t *f, float x, float y, SDL_Color c, const char *str) {
    if (f->tex == NULL) {
        /* Debug font: 8 px glyphs, centred in the line. */
        SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
        SDL_SetRenderScale(r, DEBUG_SCALE, DEBUG_SCALE);
        SDL_RenderDebugText(r, x / DEBUG_SCALE, (y + (ui_line_h - 2.0f - 8.0f * DEBUG_SCALE) / 2.0f) / DEBUG_SCALE, str);
        SDL_SetRenderScale(r, 1.0f, 1.0f);
        return;
    }
    SDL_SetTextureColorMod(f->tex, c.r, c.g, c.b);
    SDL_SetTextureAlphaMod(f->tex, c.a);
    const float yy = SDL_roundf(y + (ui_line_h - 2.0f - f->height) / 2.0f);
    for (const char *p = str; *p; p++) {
        int i = (unsigned char) *p - FIRST_GLYPH;
        if (i < 0 || i >= N_GLYPHS) i = '?' - FIRST_GLYPH;
        const SDL_FRect *g = &f->glyph[i];
        if (*p != ' ') {
            const SDL_FRect dst = { SDL_roundf(x), yy, g->w, g->h };
            SDL_RenderTexture(r, f->tex, g, &dst);
        }
        x += g->w;
    }
}

void ui_text(SDL_Renderer *r, float x, float y, SDL_Color c, const char *str) {
    font_draw(r, &fonts[FONT_MONO], x, y, c, str);
}

float ui_text_width(const char *str) {
    return font_width(&fonts[FONT_MONO], str);
}

void ui_text_right(SDL_Renderer *r, float x_right, float y, SDL_Color c, const char *str) {
    ui_text(r, x_right - ui_text_width(str), y, c, str);
}

void ui_title(SDL_Renderer *r, float x, float y, SDL_Color c, const char *str) {
    font_draw(r, fonts[FONT_DISPLAY].tex ? &fonts[FONT_DISPLAY] : &fonts[FONT_MONO], x, y, c, str);
}

float ui_title_width(const char *str) {
    return font_width(fonts[FONT_DISPLAY].tex ? &fonts[FONT_DISPLAY] : &fonts[FONT_MONO], str);
}

void ui_row_kv(SDL_Renderer *r, float x, float x_right, float y, const char *label,
               SDL_Color vc, const char *value) {
    ui_text(r, x, y, UI_MUTED, label);
    ui_text_right(r, x_right, y, vc, value);
}

float ui_heading(SDL_Renderer *r, float x, float x_right, float y, const char *title) {
    ui_title(r, x, y, UI_AMBER, title);
    const float lx = x + ui_title_width(title) + 10.0f;
    const float ly = y + ui_line_h / 2.0f;
    if (lx < x_right) ui_line(r, lx, ly, x_right, ly, UI_LINE);
    return y + ui_line_h + 4;
}

void ui_fill(SDL_Renderer *r, SDL_FRect rc, SDL_Color c) {
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
    SDL_RenderFillRect(r, &rc);
}

void ui_frame(SDL_Renderer *r, SDL_FRect rc, SDL_Color c) {
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
    SDL_RenderRect(r, &rc);
}

void ui_line(SDL_Renderer *r, float x0, float y0, float x1, float y1, SDL_Color c) {
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
    SDL_RenderLine(r, x0, y0, x1, y1);
}

void ui_arrow_down(SDL_Renderer *r, float cx, float cy, float w, SDL_Color c) {
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
    for (float i = 0; i < w / 2.0f; i += 1.0f)
        SDL_RenderLine(r, cx - w / 2.0f + i, cy - w / 4.0f + i, cx + w / 2.0f - i, cy - w / 4.0f + i);
}

bool ui_in_rect(const SDL_FRect *rc, float x, float y) {
    return x >= rc->x && x < rc->x + rc->w && y >= rc->y && y < rc->y + rc->h;
}

void ui_mouse(SDL_Renderer *r, float *x, float *y) {
    SDL_GetMouseState(x, y);
    SDL_RenderCoordinatesFromWindow(r, *x, *y, x, y);
}

SDL_FRect ui_fit_rect(int img_w, int img_h, SDL_FRect area) {
    float scale = SDL_min(area.w / (float) img_w, area.h / (float) img_h);
    float w = (float) img_w * scale, h = (float) img_h * scale;
    return (SDL_FRect){ area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h };
}

/* ---------- camera image ---------- */

bool ui_image_update(SDL_Renderer *r, ui_image_t *img, const uint8_t *gray, int w, int h) {
    const size_t n = (size_t) w * (size_t) h;
    if (img->tex == NULL || img->w != w || img->h != h) {
        ui_image_destroy(img);
        img->tex = SDL_CreateTexture(r, SDL_PIXELFORMAT_XRGB8888, SDL_TEXTUREACCESS_STREAMING, w, h);
        if (img->tex == NULL) {
            SDL_Log("SDL_CreateTexture: %s", SDL_GetError());
            return false;
        }
        SDL_SetTextureScaleMode(img->tex, SDL_SCALEMODE_NEAREST);
        img->xrgb = malloc(n * sizeof *img->xrgb);
        if (img->xrgb == NULL) {
            ui_image_destroy(img);
            return false;
        }
        img->w = w;
        img->h = h;
    }
    for (size_t i = 0; i < n; i++) {
        const uint32_t v = gray[i];
        img->xrgb[i] = 0xFF000000u | (v << 16) | (v << 8) | v;
    }
    return SDL_UpdateTexture(img->tex, NULL, img->xrgb, w * (int) sizeof *img->xrgb);
}

void ui_image_destroy(ui_image_t *img) {
    if (img->tex) SDL_DestroyTexture(img->tex);
    free(img->xrgb);
    *img = (ui_image_t){0};
}

/* ---------- line detection ---------- */

void ui_run_detection(const line_algo_t *algo, const uint8_t *img, int w, int h,
                      const line_params_t *p, ui_detection_t *d) {
    memset(d, 0, sizeof *d);
    const uint64_t t0 = SDL_GetPerformanceCounter();
    algo->fn(img, w, h, p, &d->res, &d->dbg);
    const uint64_t t1 = SDL_GetPerformanceCounter();
    d->us = (double) (t1 - t0) * 1e6 / (double) SDL_GetPerformanceFrequency();
}

/* Image coordinates -> window coordinates. */
static SDL_FPoint to_screen(SDL_FRect dst, int w, int h, float x, float y) {
    return (SDL_FPoint){ dst.x + x * dst.w / (float) w, dst.y + y * dst.h / (float) h };
}

/* A line three window pixels wide, so it stays visible when scaled up. */
static void thick_line(SDL_Renderer *r, SDL_FPoint a, SDL_FPoint b) {
    for (int o = -1; o <= 1; o++)
        SDL_RenderLine(r, a.x + (float) o, a.y, b.x + (float) o, b.y);
}

void ui_draw_detection(SDL_Renderer *r, SDL_FRect dst, int w, int h, const line_params_t *p,
                       const line_result_t *res, const line_debug_t *dbg, SDL_Color c,
                       bool with_points) {
    if (!res->found) return;

    const float yref = line_ref_y(p, h);
    const float xref = 0.5f * (float) w + res->offset_px;
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);

    if (isnan(res->heading_deg)) {
        /* Offset only: a short vertical mark on the reference row. */
        thick_line(r, to_screen(dst, w, h, xref, yref - 10.0f),
                      to_screen(dst, w, h, xref, yref + 10.0f));
    } else {
        /* x(y) = xref + (yref - y) * tan(heading), drawn over the full height. */
        const float k = tanf(res->heading_deg * (SDL_PI_F / 180.0f));
        thick_line(r, to_screen(dst, w, h, xref + yref * k, 0.0f),
                      to_screen(dst, w, h, xref + (yref - (float) h) * k, (float) h));
    }

    if (with_points && dbg != NULL) {
        const float sz = SDL_max(4.0f, 1.5f * dst.w / (float) w);
        for (int i = 0; i < dbg->n; i++) {
            const SDL_FPoint pt = to_screen(dst, w, h, dbg->x[i], dbg->y[i]);
            ui_fill(r, (SDL_FRect){ pt.x - sz / 2, pt.y - sz / 2, sz, sz }, UI_AMBER_LIGHT);
        }
    }
}

void ui_draw_ref_row(SDL_Renderer *r, SDL_FRect dst, int w, int h, const line_params_t *p) {
    const SDL_FPoint left  = to_screen(dst, w, h, 0.0f, line_ref_y(p, h));
    const SDL_FPoint right = to_screen(dst, w, h, (float) w, line_ref_y(p, h));
    ui_fill(r, (SDL_FRect){ left.x, left.y - 1, 24, 3 }, UI_CYAN);
    ui_fill(r, (SDL_FRect){ right.x - 24, right.y - 1, 24, 3 }, UI_CYAN);
}
