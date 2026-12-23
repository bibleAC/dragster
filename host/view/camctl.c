#include "camctl.h"

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "ui.h"

/* OV7725 registers (lib/ov7725/ov7725_regs.h in the firmware has them all). */
enum {
    R_GAIN = 0x00, R_AECH = 0x08, R_COM3 = 0x0C, R_AEC = 0x10, R_COM8 = 0x13, R_AEW = 0x24, R_AEB = 0x25,
    R_BRIGHT = 0x9B, R_CNTRST = 0x9C, R_SDE = 0xA6, R_SIGN = 0xAB,
};
#define COM3_VFLIP           0x80       /* picture upside down */
#define COM3_MIRROR          0x40       /* picture left-right */
#define COM8_AEC_EN          0x01
#define COM8_AGC_EN          0x04
#define SDE_CONTRAST_BRIGHT  0x04
#define SIGN_BRIGHT_NEG      0x08
#define AE_BAND              8          /* AEW / AEB = target +- this */

/* names[] in cam_save() follows this order */
const uint8_t cam_poll_regs[] = { R_COM8, R_GAIN, R_AECH, R_AEC, R_AEW, R_AEB, R_BRIGHT, R_CNTRST, R_SDE, R_SIGN, R_COM3 };
const int     cam_n_poll_regs = (int) sizeof cam_poll_regs;

typedef struct {
    const char *name;
    bool        toggle;
    int         min, max, step, def;
} cam_def_t;

static const cam_def_t defs[CAM_N] = {
    [CAM_AEC]      = { "auto exposure", true,     0,    1, 1,   1 },
    [CAM_EXPOSURE] = { "exposure",      false,    0, 1023, 4,  64 },
    [CAM_AGC]      = { "auto gain",     true,     0,    1, 1,   1 },
    [CAM_GAIN]     = { "gain",          false,    0,  255, 1,   0 },
    [CAM_TARGET]   = { "ae target",     false,   16,  240, 2, 108 },
    [CAM_BRIGHT]   = { "brightness",    false, -255,  255, 2,   0 },
    [CAM_CONTRAST] = { "contrast",      false,    0,  255, 1,  32 },
    [CAM_FLIP]     = { "flip (vert)",   true,     0,    1, 1,   0 },
    [CAM_MIRROR]   = { "mirror (horiz)",true,     0,    1, 1,   0 },
};

void cam_init(cam_t *c) {
    memset(c, 0, sizeof *c);
    c->drag = -1;
}

bool cam_ready(const cam_t *c) {
    for (int i = 0; i < cam_n_poll_regs; i++)
        if (!c->have[cam_poll_regs[i]]) return false;
    return true;
}

/* ---------- values <-> registers ---------- */

static int get(const cam_t *c, cam_ctl_t k) {
    const uint8_t *r = c->reg;
    switch (k) {
    case CAM_AEC:      return (r[R_COM8] & COM8_AEC_EN) != 0;
    case CAM_EXPOSURE: return (r[R_AECH] << 8) | r[R_AEC];
    case CAM_AGC:      return (r[R_COM8] & COM8_AGC_EN) != 0;
    case CAM_GAIN:     return r[R_GAIN];
    case CAM_TARGET:   return (r[R_AEW] + r[R_AEB]) / 2;
    case CAM_BRIGHT:   return (r[R_SIGN] & SIGN_BRIGHT_NEG) ? -(int) r[R_BRIGHT] : r[R_BRIGHT];
    case CAM_CONTRAST: return r[R_CNTRST];
    case CAM_FLIP:     return (r[R_COM3] & COM3_VFLIP) != 0;
    case CAM_MIRROR:   return (r[R_COM3] & COM3_MIRROR) != 0;
    default:           return 0;
    }
}

/* Change the copy now and queue the write (if the value changed). */
static void put(cam_t *c, uint8_t reg, uint8_t val) {
    if (c->have[reg] && c->reg[reg] == val) return;
    c->reg[reg] = val;
    for (int i = 0; i < c->n_ops; i++)          /* a newer value replaces a queued one */
        if (c->ops[i].reg == reg) { c->ops[i].val = val; return; }
    if (c->n_ops < CAM_MAX_OPS) c->ops[c->n_ops++] = (cam_op_t){ reg, val };
}

static void set(cam_t *c, cam_ctl_t k, int v) {
    const cam_def_t *d = &defs[k];
    if (v < d->min) v = d->min;
    if (v > d->max) v = d->max;
    uint8_t *r = c->reg;
    switch (k) {
    case CAM_AEC:
        put(c, R_COM8, (uint8_t) (v ? r[R_COM8] | COM8_AEC_EN : r[R_COM8] & ~COM8_AEC_EN));
        break;
    case CAM_EXPOSURE:                          /* manual from now on */
        put(c, R_COM8, (uint8_t) (r[R_COM8] & ~COM8_AEC_EN));
        put(c, R_AECH, (uint8_t) (v >> 8));
        put(c, R_AEC,  (uint8_t) v);
        break;
    case CAM_AGC:
        put(c, R_COM8, (uint8_t) (v ? r[R_COM8] | COM8_AGC_EN : r[R_COM8] & ~COM8_AGC_EN));
        break;
    case CAM_GAIN:
        put(c, R_COM8, (uint8_t) (r[R_COM8] & ~COM8_AGC_EN));
        put(c, R_GAIN, (uint8_t) v);
        break;
    case CAM_TARGET:
        put(c, R_AEW, (uint8_t) SDL_min(255, v + AE_BAND));
        put(c, R_AEB, (uint8_t) SDL_max(0, v - AE_BAND));
        break;
    case CAM_BRIGHT:
        put(c, R_SDE, (uint8_t) (r[R_SDE] | SDE_CONTRAST_BRIGHT));
        put(c, R_SIGN, (uint8_t) (v < 0 ? r[R_SIGN] | SIGN_BRIGHT_NEG : r[R_SIGN] & ~SIGN_BRIGHT_NEG));
        put(c, R_BRIGHT, (uint8_t) abs(v));
        break;
    case CAM_CONTRAST:
        put(c, R_SDE, (uint8_t) (r[R_SDE] | SDE_CONTRAST_BRIGHT));
        put(c, R_CNTRST, (uint8_t) v);
        break;
    case CAM_FLIP:
        put(c, R_COM3, (uint8_t) (v ? r[R_COM3] | COM3_VFLIP : r[R_COM3] & ~COM3_VFLIP));
        break;
    case CAM_MIRROR:
        put(c, R_COM3, (uint8_t) (v ? r[R_COM3] | COM3_MIRROR : r[R_COM3] & ~COM3_MIRROR));
        break;
    default:
        break;
    }
}

/* Backspace: exposure and gain go back to automatic, the rest to the camera's default. */
static void reset(cam_t *c, cam_ctl_t k) {
    if (k == CAM_EXPOSURE) set(c, CAM_AEC, 1);
    else if (k == CAM_GAIN) set(c, CAM_AGC, 1);
    else set(c, k, defs[k].def);
}

/* Gain register -> multiplier: bits 7..4 each double, bits 3..0 add sixteenths. */
static float gain_x(int g) {
    float x = 1.0f + (float) (g & 15) / 16.0f;
    for (int b = 4; b < 8; b++) if (g & (1 << b)) x *= 2.0f;
    return x;
}

static bool is_auto(const cam_t *c, cam_ctl_t k) {
    return (k == CAM_EXPOSURE && get(c, CAM_AEC)) || (k == CAM_GAIN && get(c, CAM_AGC));
}

static void format(const cam_t *c, cam_ctl_t k, char *out, size_t size) {
    const int v = get(c, k);
    switch (k) {
    case CAM_AEC:
    case CAM_AGC:
    case CAM_FLIP:
    case CAM_MIRROR:   snprintf(out, size, "%s", v ? "on" : "off"); break;
    case CAM_GAIN:     snprintf(out, size, "%s%.2fx", is_auto(c, k) ? "a " : "", (double) gain_x(v)); break;
    case CAM_CONTRAST: snprintf(out, size, "%.2fx", (double) v / 32.0); break;
    case CAM_EXPOSURE: snprintf(out, size, "%s%d", is_auto(c, k) ? "a " : "", v); break;
    case CAM_BRIGHT:   snprintf(out, size, "%+d", v); break;
    default:           snprintf(out, size, "%d", v); break;
    }
}

/* ---------- panel ---------- */

static int row_at(const cam_t *c, float x, float y) {
    if (!c->drawn) return -1;
    for (int k = 0; k < CAM_N; k++)
        if (ui_in_rect(&c->row[k], x, y)) return k;
    return -1;
}

static int value_at(cam_ctl_t k, float track_x, float track_w, float mx) {
    float f = (mx - track_x) / track_w;
    f = f < 0.0f ? 0.0f : f > 1.0f ? 1.0f : f;
    return defs[k].min + (int) lroundf(f * (float) (defs[k].max - defs[k].min));
}

bool cam_event(cam_t *c, SDL_Renderer *r, const SDL_Event *e, bool keys) {
    if (e->type == SDL_EVENT_MOUSE_BUTTON_UP && e->button.button == SDL_BUTTON_LEFT) c->drag = -1;
    if (!cam_ready(c)) return false;
    switch (e->type) {
    case SDL_EVENT_MOUSE_BUTTON_DOWN: {
        const int k = row_at(c, e->button.x, e->button.y);
        if (k < 0) return false;
        c->sel = k;
        if (e->button.button == SDL_BUTTON_RIGHT) { reset(c, (cam_ctl_t) k); return true; }
        if (e->button.button != SDL_BUTTON_LEFT) return true;
        if (defs[k].toggle) { set(c, (cam_ctl_t) k, !get(c, (cam_ctl_t) k)); return true; }
        if (ui_in_rect(&c->track[k], e->button.x, e->button.y)) {
            c->drag = k;
            c->drag_x = c->track[k].x + 8;
            c->drag_w = c->track[k].w - 16;
            set(c, (cam_ctl_t) k, value_at((cam_ctl_t) k, c->drag_x, c->drag_w, e->button.x));
        }
        return true;
    }
    case SDL_EVENT_MOUSE_MOTION:
        if (c->drag < 0) return false;
        set(c, (cam_ctl_t) c->drag, value_at((cam_ctl_t) c->drag, c->drag_x, c->drag_w, e->motion.x));
        return true;
    case SDL_EVENT_MOUSE_WHEEL: {
        float mx, my;
        ui_mouse(r, &mx, &my);
        const int k = row_at(c, mx, my);
        if (k < 0 || e->wheel.y == 0.0f) return false;
        c->sel = k;
        const int mult = (SDL_GetModState() & SDL_KMOD_SHIFT) ? 10 : 1;
        const int dir = e->wheel.y > 0.0f ? 1 : -1;
        set(c, (cam_ctl_t) k, defs[k].toggle ? dir > 0 : get(c, (cam_ctl_t) k) + dir * mult * defs[k].step);
        return true;
    }
    case SDL_EVENT_KEY_DOWN: {
        if (!keys) return false;
        const SDL_Keycode key = e->key.key;
        const int mult = (e->key.mod & SDL_KMOD_SHIFT) ? 10 : 1;
        const cam_ctl_t k = (cam_ctl_t) c->sel;
        if (key == SDLK_UP)   { c->sel = (c->sel + CAM_N - 1) % CAM_N; return true; }
        if (key == SDLK_DOWN) { c->sel = (c->sel + 1) % CAM_N;         return true; }
        int dir = 0;
        if (key == SDLK_EQUALS || key == SDLK_PLUS || key == SDLK_KP_PLUS) dir = 1;
        if (key == SDLK_MINUS || key == SDLK_KP_MINUS)                     dir = -1;
        if (dir != 0) {
            set(c, k, defs[k].toggle ? dir > 0 : get(c, k) + dir * mult * defs[k].step);
            return true;
        }
        if (key == SDLK_BACKSPACE) { reset(c, k); return true; }
        return false;
    }
    default:
        return false;
    }
}

float cam_draw(cam_t *c, SDL_Renderer *r, float x, float x_right, float y) {
    c->drawn = false;
    if (!cam_ready(c)) {
        ui_text(r, x, y, UI_FAINT, "reading the camera ...");
        return y + UI_LINE_H;
    }
    const float track_x = x + UI_CHAR_W * 15 + 6;
    const float track_r = x_right - UI_CHAR_W * 8 - 10;
    char val[32];
    for (int k = 0; k < CAM_N; k++) {
        const cam_def_t *d = &defs[k];
        const SDL_FRect row = { x - 6, y - 3, x_right - x + 12, UI_LINE_H };
        c->row[k] = row;
        if (k == c->sel) {
            ui_fill(r, row, UI_HOVER);
            ui_fill(r, (SDL_FRect){ row.x, row.y, 3, row.h }, UI_AMBER);
        }
        const int  v    = get(c, (cam_ctl_t) k);
        const bool autom = is_auto(c, (cam_ctl_t) k);
        const SDL_Color tc = autom ? UI_MUTED : UI_TEXT;
        ui_text(r, x, y, tc, d->name);
        format(c, (cam_ctl_t) k, val, sizeof val);
        const bool is_auto_switch = k == CAM_AEC || k == CAM_AGC;     /* off = manual: worth noticing */
        ui_text_right(r, x_right, y, !d->toggle ? tc : !is_auto_switch ? UI_TEXT : v ? UI_GREEN : UI_AMBER, val);

        const SDL_FRect t = { track_x, row.y, track_r - track_x, row.h };
        c->track[k] = (SDL_FRect){ t.x - 8, t.y, t.w + 16, t.h };
        const float cy = t.y + t.h / 2.0f;
        if (d->toggle) {                        /* a switch: track with the knob at one end */
            const SDL_FRect sw = { t.x, cy - 6, 30, 12 };
            ui_fill(r, sw, v ? UI_TEAL : UI_LINE);
            ui_fill(r, (SDL_FRect){ v ? sw.x + sw.w - 12 : sw.x, sw.y, 12, 12 }, UI_TEXT);
        } else {
            const float f  = (float) (v - d->min) / (float) (d->max - d->min);
            const float df = (float) (d->def - d->min) / (float) (d->max - d->min);
            const float hx = t.x + t.w * SDL_clamp(f, 0.0f, 1.0f);
            ui_fill(r, (SDL_FRect){ t.x, cy - 2, t.w, 4 }, UI_LINE);
            ui_fill(r, (SDL_FRect){ t.x, cy - 2, hx - t.x, 4 }, autom ? UI_FAINT : UI_TEAL);
            if (!autom || k == CAM_TARGET) ui_fill(r, (SDL_FRect){ t.x + t.w * df - 1, cy - 6, 2, 12 }, UI_MUTED);
            ui_fill(r, (SDL_FRect){ hx - 3, cy - 7, 6, 14 }, k == c->drag ? UI_AMBER_LIGHT : autom ? UI_MUTED : UI_TEXT);
        }
        y += UI_LINE_H;
    }
    c->drawn = true;
    return y;
}

bool cam_save(const cam_t *c) {
    if (!cam_ready(c)) return false;
    if (mkdir("params", S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH) != 0 && errno != EEXIST) {
        perror("params");
        return false;
    }
    FILE *f = fopen("params/camera.txt", "w");
    if (f == NULL) {
        perror("params/camera.txt");
        return false;
    }
    fprintf(f, "# OV7725 registers set in the viewer: reg value (hex)\n");
    for (int i = 0; i < cam_n_poll_regs; i++)
        fprintf(f, "0x%02X 0x%02X\n", cam_poll_regs[i], c->reg[cam_poll_regs[i]]);
    const bool ok = fclose(f) == 0;

    /* For the C table: only what differs from the reset value, and not the
     * registers the camera keeps changing itself (exposure with auto exposure
     * on, gain with auto gain on): ov7725_init() reads every entry back to
     * verify it, and those would no longer match. */
    static const char *const names[] = { "COM8", "GAIN", "AECH", "AEC", "AEW", "AEB", "BRIGHT", "CNTRST", "SDE", "SIGN", "COM3" };
    static const uint8_t reset_val[] = { 0xCF, 0x00, 0x00, 0x40, 0x75, 0x63, 0x00, 0x20, 0x06, 0x06, 0x10 };
    printf("saved params/camera.txt; for the table in ov7725_init() (changes from reset only):\n");
    int n = 0;
    for (int i = 0; i < cam_n_poll_regs; i++) {
        const uint8_t reg = cam_poll_regs[i], v = c->reg[reg];
        if ((reg == R_AECH || reg == R_AEC) && (c->reg[R_COM8] & COM8_AEC_EN)) continue;
        if (reg == R_GAIN && (c->reg[R_COM8] & COM8_AGC_EN)) continue;
        if (v == reset_val[i]) continue;
        printf("    { OV7725_REG_%s,%*s0x%02X },\n", names[i], (int) (8 - strlen(names[i])), "", v);
        n++;
    }
    if (n == 0) printf("    (nothing: all at their reset values)\n");
    fflush(stdout);
    return ok;
}
