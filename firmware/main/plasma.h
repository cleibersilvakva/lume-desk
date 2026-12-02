/*
 * Palette-cycling plasma: the pattern (an 8-bit index per pixel) is computed once; each frame only looks the
 * indices up in a 256-colour palette shifted by an offset. The dark scrim (per-column shade bands) and the
 * rounded corners (alpha against the screen background) are baked into the lookup, so LVGL draws one opaque
 * RGB565 canvas and nothing has to be blended over it.
 */
#pragma once
#include <stdbool.h>
#include <stdint.h>

#include "lvgl.h"

typedef enum { PAL_AURORA, PAL_BRASA, PAL_ALERTA, PAL_CEU, PAL_NEVOA, PAL_COUNT } plasma_pal_t;

typedef struct {
    lv_obj_t *canvas;
    int w, h, half;      /* half: pattern at half resolution, written as 2x2 blocks */
    uint8_t *idx;        /* pattern, (w>>half) * (h>>half) */
    uint8_t *band;       /* shade band per column */
    uint8_t *alpha;      /* corner coverage per pixel, NULL = no rounding */
    uint16_t *buf;       /* RGB565 canvas buffer */
    uint16_t (*lut)[256]; /* [n_bands][256] for the current palette */
    int n_bands;
    float shade0, shade1; /* brightness at the left and right edge */
    plasma_pal_t pal;
    float off, speed;    /* palette steps per 16.7 ms */
    int last;
} plasma_t;

/* Creates the canvas under parent. radius: corner radius blended into bg_rgb (0 = square). */
plasma_t *plasma_create(lv_obj_t *parent, int w, int h, int half, int radius, uint32_t bg_rgb, float shade0,
                        float shade1, int n_bands, plasma_pal_t pal, float seed);
void plasma_set_pal(plasma_t *p, plasma_pal_t pal);
/* advances by dt_ms; redraws and invalidates only when the integer offset moved. */
void plasma_step(plasma_t *p, uint32_t dt_ms);
void plasma_destroy(plasma_t *p);
