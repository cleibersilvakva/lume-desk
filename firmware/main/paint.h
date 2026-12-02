/*
 * Tiny anti-aliased software painter for the baked art (record, label, tonearm, sprites).
 * Targets LVGL's ARGB8888 layout (bytes B, G, R, A; straight alpha). Shapes are signed-distance based, so a
 * "soft" edge of a few px doubles as the blur of a shadow.
 */
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint8_t *px; /* w * h * 4 */
    int w, h;
    int ox, oy;             /* screen position of px[0]: shapes are given in screen coordinates */
    int dx0, dy0, dx1, dy1; /* canvas rect touched since pt_dirty_reset (inclusive; empty if dx1 < dx0) */
} pt_canvas_t;

/* Colour stops for gradients: argb (alpha used) at pos 0..1, ascending. */
typedef struct {
    uint32_t argb;
    float pos;
} pt_stop_t;

typedef struct {
    uint32_t argb;          /* flat colour when n_stops == 0 */
    const pt_stop_t *stops; /* optional gradient */
    int n_stops;
    /* gradient axis: LINEAR from (x0,y0) to (x1,y1); RADIAL centre (x0,y0) radius r */
    enum { PT_LINEAR, PT_RADIAL, PT_SWEEP } kind;
    float x0, y0, x1, y1, r;
    float opa;  /* 0..1, multiplies everything */
    float soft; /* edge softness in px (0.5..1 = plain AA, larger = blurred) */
} pt_paint_t;

void pt_clear(pt_canvas_t *c);
void pt_clear_rect(pt_canvas_t *c, int x0, int y0, int x1, int y1); /* canvas coords, inclusive */
void pt_dirty_reset(pt_canvas_t *c);
void pt_fill(pt_canvas_t *c, const pt_paint_t *p); /* whole canvas */
void pt_circle(pt_canvas_t *c, float cx, float cy, float r, const pt_paint_t *p);
/* ring with centre-line radius rm and width w; arc from start_deg sweeping sweep_deg clockwise (screen degrees,
 * 0 = 3 o'clock), butt caps. sweep >= 360 draws a full ring. */
void pt_arc(pt_canvas_t *c, float cx, float cy, float rm, float w, float start_deg, float sweep_deg,
            const pt_paint_t *p);
/* segment with round caps */
void pt_line(pt_canvas_t *c, float x0, float y0, float x1, float y1, float w, const pt_paint_t *p);
/* rounded rectangle centred at (cx, cy), rotated by deg clockwise about its centre */
void pt_rrect(pt_canvas_t *c, float cx, float cy, float hw, float hh, float rad, float deg, const pt_paint_t *p);

/* paint helpers */
static inline pt_paint_t pt_flat(uint32_t argb) {
    return (pt_paint_t){.argb = argb, .opa = 1, .soft = 0.7f};
}
static inline pt_paint_t pt_soft(uint32_t argb, float soft) {
    return (pt_paint_t){.argb = argb, .opa = 1, .soft = soft};
}

/* RGB565 helpers for full-screen and cover bakes */
static inline uint16_t pt_565(int r, int g, int b) {
    r = r < 0 ? 0 : r > 255 ? 255 : r;
    g = g < 0 ? 0 : g > 255 ? 255 : g;
    b = b < 0 ? 0 : b > 255 ? 255 : b;
    return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
}
/* ordered-dither offset for (x, y), in 1/16 of an LSB step: add before quantising dark gradients */
extern const uint8_t pt_bayer4[16];
uint16_t pt_565_dither(float r, float g, float b, int x, int y);

/* rotate (x, y) about (ox, oy) by deg clockwise on screen */
void pt_rot(float ox, float oy, float deg, float *x, float *y);
