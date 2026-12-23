/*
 * camctl: the OV7725's exposure, gain, tone and orientation (flip, mirror), set from the viewer while
 * it streams from the Teensy (registers over USB, see serial.h).
 *
 * The panel works on a copy of the camera's registers (cam_t.reg) that the
 * serial thread keeps fresh by reading them a few times a second, so with
 * auto exposure on you see what the camera picked. A change is written to
 * that copy at once (the slider doesn't jump back) and queued as register
 * writes for the serial thread. Touching exposure or gain switches its
 * automatic control off, so the value stays where you put it.
 *
 * The settings are lost when the Teensy restarts: P prints them as a C
 * table for ov7725_init() and saves them to params/camera.txt.
 */
#ifndef CAMCTL_H
#define CAMCTL_H

#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stdint.h>

typedef enum {
    CAM_AEC, CAM_EXPOSURE, CAM_AGC, CAM_GAIN, CAM_TARGET, CAM_BRIGHT, CAM_CONTRAST,
    CAM_FLIP, CAM_MIRROR,
    CAM_N
} cam_ctl_t;

#define CAM_MAX_OPS 32

typedef struct {
    uint8_t reg, val;
} cam_op_t;

/* The registers the panel shows; the serial thread reads these. */
extern const uint8_t cam_poll_regs[];
extern const int     cam_n_poll_regs;

typedef struct {
    uint8_t   reg[256];                 /* the camera's registers, as last read or written */
    bool      have[256];
    cam_op_t  ops[CAM_MAX_OPS];         /* writes waiting for the serial thread */
    int       n_ops;

    /* panel */
    int       sel;                      /* selected row */
    int       drag;                     /* row being dragged, -1 none */
    float     drag_x, drag_w;
    SDL_FRect row[CAM_N], track[CAM_N];
    bool      drawn;                    /* rows above are valid */
} cam_t;

void cam_init(cam_t *c);

/* Have all the registers the panel needs been read? */
bool cam_ready(const cam_t *c);

/* Mouse on the rows always; Up/Down, - / =, Backspace only if keys. True if used. */
bool cam_event(cam_t *c, SDL_Renderer *r, const SDL_Event *e, bool keys);

/* The rows from y down; returns the y below them. */
float cam_draw(cam_t *c, SDL_Renderer *r, float x, float x_right, float y);

/* params/camera.txt and a C table on stdout. */
bool cam_save(const cam_t *c);

#endif
