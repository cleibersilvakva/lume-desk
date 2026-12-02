/* Weather icons painted with paint.c on a 64-unit grid, scaled to the canvas; t (seconds) drives the motion. */
#pragma once
#include "paint.h"

typedef enum { W_SOL, W_PARCIAL, W_NUBLADO, W_CHUVA, W_TEMPESTADE, W_NEVE, W_NOITE } wkind_t;

wkind_t wicon_kind(const char *name); /* "sol", "parcial", ... (unknown -> nublado) */
/* clears c and paints the icon filling it; t = 0 gives the still pose */
void wicon_paint(pt_canvas_t *c, wkind_t k, float t);
