/*
 * ui: drawing helpers for the viewer, in the MERIDIAN theme (colours from
 * ~/.dotfiles/meridian/quickshell/meridian/Theme.qml): text, sidebar rows
 * and headings, the camera image texture, and the line-detection overlay.
 *
 * Text uses MartianMono Nerd Font (body) and Oxanium (headings) through
 * SDL3_ttf, found with fc-match. Each font is rendered once into a glyph
 * atlas (printable ASCII), so drawing text is just copying rectangles.
 * If a font can't be loaded, SDL's built-in 8x8 debug font is used instead.
 */
#ifndef UI_H
#define UI_H

#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "linedet.h"

/* Font sizes in pixels. */
#define UI_MONO_PX      15.0f
#define UI_DISPLAY_PX   15.0f
#define UI_PAD          12.0f

/* Set by ui_init from the loaded font (monospace: every glyph is as wide). */
extern float ui_char_w;
extern float ui_line_h;
#define UI_CHAR_W ui_char_w
#define UI_LINE_H ui_line_h

/* ---------- MERIDIAN palette ---------- */

/* surfaces */
extern const SDL_Color UI_DESK;         /* window background */
extern const SDL_Color UI_SURFACE;      /* sidebar */
extern const SDL_Color UI_SURFACE_LOW;  /* plot backgrounds */
extern const SDL_Color UI_RAISED;       /* boxes, tracks */
extern const SDL_Color UI_HOVER;        /* selected row */
extern const SDL_Color UI_LINE;         /* borders, rules */
extern const SDL_Color UI_LINE_SOFT;
/* text */
extern const SDL_Color UI_TEXT;
extern const SDL_Color UI_MUTED;        /* labels */
extern const SDL_Color UI_FAINT;        /* help, scale labels */
/* accents */
extern const SDL_Color UI_AMBER;        /* headings, selection */
extern const SDL_Color UI_AMBER_LIGHT;  /* changed knobs, debug points */
extern const SDL_Color UI_ORANGE;       /* what the robot detected */
extern const SDL_Color UI_TEAL;         /* what the PC detected */
extern const SDL_Color UI_GREEN;        /* good */
extern const SDL_Color UI_RED;          /* errors, "no line" */
extern const SDL_Color UI_BLUE;
extern const SDL_Color UI_CYAN;         /* reference row marks */
/* the beige bar */
extern const SDL_Color UI_BAR;
extern const SDL_Color UI_BAR_TEXT;
extern const SDL_Color UI_BAR_MUTED;

/* One colour per algorithm (index % UI_N_ALGO_COLORS). */
extern const SDL_Color UI_ALGO_COLORS[];
extern const int       UI_N_ALGO_COLORS;
SDL_Color ui_algo_color(int algo);

/* ---------- setup ---------- */

/* Load the fonts for this renderer; false only on a real error (a missing
 * font just falls back to the debug font, with a message). */
bool ui_init(SDL_Renderer *r);
void ui_quit(void);

/* ---------- text and layout ---------- */

void  ui_text(SDL_Renderer *r, float x, float y, SDL_Color c, const char *str);
void  ui_text_right(SDL_Renderer *r, float x_right, float y, SDL_Color c, const char *str);
float ui_text_width(const char *str);
/* Heading font (Oxanium); same metrics as ui_text otherwise. */
void  ui_title(SDL_Renderer *r, float x, float y, SDL_Color c, const char *str);
float ui_title_width(const char *str);
/* "label ........ value" on one line. */
void  ui_row_kv(SDL_Renderer *r, float x, float x_right, float y, const char *label,
                SDL_Color vc, const char *value);
/* Section heading with a thin rule under it; returns the y below it. */
float ui_heading(SDL_Renderer *r, float x, float x_right, float y, const char *title);

void  ui_fill(SDL_Renderer *r, SDL_FRect rc, SDL_Color c);
void  ui_frame(SDL_Renderer *r, SDL_FRect rc, SDL_Color c);
void  ui_line(SDL_Renderer *r, float x0, float y0, float x1, float y1, SDL_Color c);
void  ui_arrow_down(SDL_Renderer *r, float cx, float cy, float w, SDL_Color c);

bool  ui_in_rect(const SDL_FRect *rc, float x, float y);
/* Mouse position in render coordinates. */
void  ui_mouse(SDL_Renderer *r, float *x, float *y);
/* Largest rectangle with the image's aspect ratio that fits the area, centred in it. */
SDL_FRect ui_fit_rect(int img_w, int img_h, SDL_FRect area);

/* ---------- camera image ---------- */

typedef struct {
    SDL_Texture *tex;
    uint32_t    *xrgb;                  /* conversion buffer */
    int          w, h;
} ui_image_t;

/* Upload grey pixels, (re)creating the texture when the size changes. */
bool ui_image_update(SDL_Renderer *r, ui_image_t *img, const uint8_t *gray, int w, int h);
void ui_image_destroy(ui_image_t *img);

/* ---------- line detection ---------- */

typedef struct {
    line_result_t res;
    line_debug_t  dbg;
    double        us;                   /* time the algorithm took */
} ui_detection_t;

void ui_run_detection(const line_algo_t *algo, const uint8_t *img, int w, int h,
                      const line_params_t *p, ui_detection_t *d);

/* Detected line (and the debug points) over the image drawn at dst. */
void ui_draw_detection(SDL_Renderer *r, SDL_FRect dst, int w, int h, const line_params_t *p,
                       const line_result_t *res, const line_debug_t *dbg, SDL_Color c,
                       bool with_points);
/* Marks at both ends of the reference row. */
void ui_draw_ref_row(SDL_Renderer *r, SDL_FRect dst, int w, int h, const line_params_t *p);

#endif
