#include "wicon.h"

#include <math.h>
#include <string.h>

static float S; /* px per grid unit */

static void circ(pt_canvas_t *c, float x, float y, float r, uint32_t argb, float opa) {
    pt_paint_t p = pt_flat(argb);
    p.opa = opa;
    pt_circle(c, x * S, y * S, r * S, &p);
}
static void seg(pt_canvas_t *c, float x0, float y0, float x1, float y1, float w, uint32_t argb, float opa) {
    pt_paint_t p = pt_flat(argb);
    p.opa = opa;
    pt_line(c, x0 * S, y0 * S, x1 * S, y1 * S, w * S, &p);
}

/* cloud centred on the 64 grid, shifted by (dx, dy), scaled by k about (32, 40) */
static void cloud(pt_canvas_t *c, float dx, float dy, float k, uint32_t argb) {
#define CX(x) ((32 + ((x) - 32) * k + dx) * S)
#define CY(y) ((40 + ((y) - 40) * k + dy) * S)
    pt_paint_t p = pt_flat(argb);
    pt_rrect(c, CX(32.5f), CY(42), 14 * k * S, 6 * k * S, 6 * k * S, 0, &p);
    pt_circle(c, CX(24), CY(39), 7 * k * S, &p);
    pt_circle(c, CX(35), CY(33), 10.5f * k * S, &p);
    pt_circle(c, CX(45), CY(40), 6.5f * k * S, &p);
#undef CX
#undef CY
}

static void sun(pt_canvas_t *c, float cx, float cy, float r, float t) {
    float a0 = t * 25 * (float)M_PI / 180;
    for (int i = 0; i < 8; i++) {
        float a = a0 + i * (float)M_PI / 4, ca = cosf(a), sa = sinf(a);
        seg(c, cx + (r + 5) * ca, cy + (r + 5) * sa, cx + (r + 10) * ca, cy + (r + 10) * sa, 3, 0xFFFFC24B, 1);
    }
    circ(c, cx, cy, r, 0xFFFFC24B, 1);
}

wkind_t wicon_kind(const char *n) {
    static const char *names[] = {"sol", "parcial", "nublado", "chuva", "tempestade", "neve", "noite"};
    for (int i = 0; i < 7; i++)
        if (strcmp(n, names[i]) == 0) return (wkind_t)i;
    return W_NUBLADO;
}

void wicon_paint(pt_canvas_t *c, wkind_t k, float t) {
    pt_clear(c);
    S = c->w / 64.0f;
    float drift = sinf(t * 1.25f) * 2.5f;
    switch (k) {
    case W_SOL:
        sun(c, 32, 32, 10, t);
        break;
    case W_PARCIAL:
        sun(c, 24, 22, 8.5f, t);
        cloud(c, drift, 2, 1, 0xFFD5DCE6);
        break;
    case W_NUBLADO:
        cloud(c, -7 - drift * 0.6f, -8, 0.8f, 0xFF8B95A5);
        cloud(c, drift, 2, 1, 0xFFD5DCE6);
        break;
    case W_CHUVA:
        cloud(c, drift * 0.5f, -2, 1, 0xFFAEB8C6);
        for (int i = 0; i < 3; i++) {
            float ph = fmodf(t / 1.05f + i * 0.33f, 1);
            if (t == 0) ph = 0.45f;
            float opa = ph < 0.2f ? ph / 0.2f : 1 - (ph - 0.2f) / 0.8f;
            float x = 25 + i * 8, y = 50 + ph * 8;
            seg(c, x, y, x - 2, y + 6, 3, 0xFF5AA9FF, opa);
        }
        break;
    case W_TEMPESTADE: {
        cloud(c, drift * 0.5f, -4, 1, 0xFF7D8796);
        float f = fmodf(t, 3.2f) / 3.2f;
        float opa = (t == 0) ? 1 : ((f > 0.62f && f < 0.66f) || (f > 0.70f && f < 0.74f)) ? 1 : 0.18f;
        seg(c, 35, 45, 29, 54, 3.4f, 0xFFFFC24B, opa);
        seg(c, 29, 54, 36, 54, 3.4f, 0xFFFFC24B, opa);
        seg(c, 36, 54, 30, 63, 3.4f, 0xFFFFC24B, opa);
        break;
    }
    case W_NEVE:
        cloud(c, drift * 0.5f, -2, 1, 0xFFC6D0DC);
        for (int i = 0; i < 3; i++) {
            float ph = fmodf(t / 2.4f + i * 0.33f, 1);
            if (t == 0) ph = 0.4f;
            float opa = ph < 0.25f ? ph / 0.25f : 1 - (ph - 0.25f) / 0.75f;
            circ(c, 24 + i * 9 + ph * 2, 51 + ph * 9, 2.4f, 0xFFEAF2FF, opa);
        }
        break;
    case W_NOITE: {
        pt_paint_t glow = pt_soft(0xFFE8E3C8, 9 * S);
        glow.opa = 0.22f;
        pt_circle(c, 30 * S, 32 * S, 15 * S, &glow);
        circ(c, 30, 32, 14, 0xFFE8E3C8, 1);
        circ(c, 25, 28, 3, 0xFFCFC9AA, 1);
        circ(c, 34, 38, 2.2f, 0xFFCFC9AA, 1);
        circ(c, 33, 25, 1.6f, 0xFFCFC9AA, 1);
        static const float st[3][4] = {{50, 14, 1.8f, 0}, {54, 30, 1.3f, 0.7f}, {46, 22, 1.1f, 1.3f}};
        for (int i = 0; i < 3; i++) {
            float o = t == 0 ? 1 : 0.25f + 0.75f * (0.5f + 0.5f * sinf((t + st[i][3]) * 2.85f));
            circ(c, st[i][0], st[i][1], st[i][2], 0xFFF4F1DE, o);
        }
        break;
    }
    }
}
