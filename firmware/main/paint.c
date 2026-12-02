#include "paint.h"

#include <math.h>
#include <string.h>

#ifdef PT_STATS
long pt_stat_eval, pt_stat_blend;
#endif
const uint8_t pt_bayer4[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};

uint16_t pt_565_dither(float r, float g, float b, int x, int y) {
    float d = (pt_bayer4[(y & 3) * 4 + (x & 3)] + 0.5f) / 16.0f; /* 0..1 of one quantisation step */
    int ri = (int)(r / 8.0f + d), gi = (int)(g / 4.0f + d), bi = (int)(b / 8.0f + d);
    ri = ri < 0 ? 0 : ri > 31 ? 31 : ri;
    gi = gi < 0 ? 0 : gi > 63 ? 63 : gi;
    bi = bi < 0 ? 0 : bi > 31 ? 31 : bi;
    return (ri << 11) | (gi << 5) | bi;
}

void pt_rot(float ox, float oy, float deg, float *x, float *y) {
    float a = deg * (float)M_PI / 180.0f, s = sinf(a), c = cosf(a);
    float dx = *x - ox, dy = *y - oy;
    *x = ox + dx * c - dy * s;
    *y = oy + dx * s + dy * c;
}

void pt_clear(pt_canvas_t *c) { memset(c->px, 0, (size_t)c->w * c->h * 4); }

void pt_clear_rect(pt_canvas_t *c, int x0, int y0, int x1, int y1) {
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > c->w - 1) x1 = c->w - 1;
    if (y1 > c->h - 1) y1 = c->h - 1;
    if (x1 < x0) return;
    for (int y = y0; y <= y1; y++) memset(c->px + ((size_t)y * c->w + x0) * 4, 0, (size_t)(x1 - x0 + 1) * 4);
}

void pt_dirty_reset(pt_canvas_t *c) { c->dx0 = c->dy0 = 1 << 20, c->dx1 = c->dy1 = -1; }

static uint32_t lerp_argb(uint32_t a, uint32_t b, float t) {
    uint32_t out = 0;
    for (int sh = 0; sh < 32; sh += 8) {
        float va = (a >> sh) & 0xFF, vb = (b >> sh) & 0xFF;
        out |= (uint32_t)(va + (vb - va) * t + 0.5f) << sh;
    }
    return out;
}

#define LUT_N 128
typedef struct {
    uint32_t lut[LUT_N];
    float ax, ay; /* linear: t = (x - x0) * ax + (y - y0) * ay */
    float inv_r;
} prep_t;

static uint32_t stops_at(const pt_paint_t *p, float t);

static void prepare(const pt_paint_t *p, prep_t *q) {
    if (p->n_stops == 0 || p->kind == PT_SWEEP) return;
    for (int i = 0; i < LUT_N; i++) q->lut[i] = stops_at(p, i / (float)(LUT_N - 1));
    float dx = p->x1 - p->x0, dy = p->y1 - p->y0, l2 = dx * dx + dy * dy;
    q->ax = l2 > 0 ? dx / l2 : 0, q->ay = l2 > 0 ? dy / l2 : 0;
    q->inv_r = p->r > 0 ? 1 / p->r : 0;
}

static inline uint32_t lut_at(const prep_t *q, float t) {
    int i = (int)(t * (LUT_N - 1) + 0.5f);
    return q->lut[i < 0 ? 0 : i >= LUT_N ? LUT_N - 1 : i];
}

static uint32_t paint_at(const pt_paint_t *p, const prep_t *q, float x, float y) {
    if (p->n_stops == 0) return p->argb;
    if (p->kind == PT_LINEAR) return lut_at(q, (x - p->x0) * q->ax + (y - p->y0) * q->ay);
    if (p->kind == PT_RADIAL)
        return lut_at(q, sqrtf((x - p->x0) * (x - p->x0) + (y - p->y0) * (y - p->y0)) * q->inv_r);
    float a = atan2f(y - p->y0, x - p->x0) * 180.0f / (float)M_PI; /* y down: clockwise from 3 o'clock */
    if (a < 0) a += 360;
    return stops_at(p, a / 360.0f);
}

static uint32_t stops_at(const pt_paint_t *p, float t) {
    const pt_stop_t *s = p->stops;
    int n = p->n_stops;
    if (t <= s[0].pos) return s[0].argb;
    if (t >= s[n - 1].pos) return s[n - 1].argb;
    for (int i = 1; i < n; i++) {
        if (t <= s[i].pos) {
            float span = s[i].pos - s[i - 1].pos;
            return lerp_argb(s[i - 1].argb, s[i].argb, span > 0 ? (t - s[i - 1].pos) / span : 0);
        }
    }
    return s[n - 1].argb;
}

/* source-over, straight alpha, integer */
static inline void blend(uint8_t *d, uint32_t argb, float cov) {
    int sa = (int)(((argb >> 24) & 0xFF) * cov + 0.5f);
    if (sa <= 0) return;
    int sr = (argb >> 16) & 0xFF, sg = (argb >> 8) & 0xFF, sb = argb & 0xFF;
    int da = d[3];
    if (da == 0 || sa >= 255) {
        d[0] = sb, d[1] = sg, d[2] = sr, d[3] = sa > 255 ? 255 : sa;
        return;
    }
    int kd = da * (255 - sa) / 255; /* destination weight */
    int oa = sa + kd;
    int inv = (1 << 16) / oa;
    d[2] = (uint8_t)(((sr * sa + d[2] * kd) * inv + (1 << 15)) >> 16);
    d[1] = (uint8_t)(((sg * sa + d[1] * kd) * inv + (1 << 15)) >> 16);
    d[0] = (uint8_t)(((sb * sa + d[0] * kd) * inv + (1 << 15)) >> 16);
    d[3] = (uint8_t)oa;
}

static inline float coverage(float d, float s, float inv2s) {
    float t = 0.5f - d * inv2s;
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    return s > 1 ? t * t * (3 - 2 * t) : t;
}

typedef float (*sdf_fn)(float x, float y, const float *a);

/* walks the bounding box [x0,x1]x[y0,y1] (screen coords) and blends the shape. With an exact distance (exact),
 * empty stretches of a row are skipped by the distance itself (a 1-Lipschitz field can't hit sooner). */
static void raster_ex(pt_canvas_t *c, float bx0, float by0, float bx1, float by1, sdf_fn f, const float *a,
                      const pt_paint_t *p, bool exact) {
    float s = p->soft < 0.5f ? 0.5f : p->soft;
    float pad = s + 1, inv2s = 1 / (2 * s);
    int x0 = (int)floorf(bx0 - pad) - c->ox, y0 = (int)floorf(by0 - pad) - c->oy;
    int x1 = (int)ceilf(bx1 + pad) - c->ox, y1 = (int)ceilf(by1 + pad) - c->oy;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > c->w - 1) x1 = c->w - 1;
    if (y1 > c->h - 1) y1 = c->h - 1;
    if (x1 < x0 || y1 < y0) return;
    prep_t q;
    prepare(p, &q);
    int tx0 = 1 << 20, tx1 = -1, ty0 = 1 << 20, ty1 = -1;
    for (int y = y0; y <= y1; y++) {
        uint8_t *row = c->px + ((size_t)y * c->w) * 4;
        float sy = y + c->oy + 0.5f;
        for (int x = x0; x <= x1; x++) {
            float sx = x + c->ox + 0.5f;
            float d = f(sx, sy, a);
#ifdef PT_STATS
            pt_stat_eval++;
#endif
            if (d >= s) {
                if (exact && d - s >= 2) x += (int)(d - s) - 1;
                continue;
            }
            float cov = coverage(d, s, inv2s) * p->opa;
            if (cov <= 0.002f) continue;
            blend(row + x * 4, paint_at(p, &q, sx, sy), cov);
#ifdef PT_STATS
            pt_stat_blend++;
#endif
            if (x < tx0) tx0 = x;
            if (x > tx1) tx1 = x;
            if (y < ty0) ty0 = y;
            ty1 = y;
        }
    }
    if (tx1 >= 0) {
        if (tx0 < c->dx0) c->dx0 = tx0;
        if (tx1 > c->dx1) c->dx1 = tx1;
        if (ty0 < c->dy0) c->dy0 = ty0;
        if (ty1 > c->dy1) c->dy1 = ty1;
    }
}

static void raster(pt_canvas_t *c, float bx0, float by0, float bx1, float by1, sdf_fn f, const float *a,
                   const pt_paint_t *p) {
    raster_ex(c, bx0, by0, bx1, by1, f, a, p, true);
}

static float sdf_all(float x, float y, const float *a) {
    (void)x, (void)y, (void)a;
    return -100;
}

void pt_fill(pt_canvas_t *c, const pt_paint_t *p) {
    raster(c, c->ox, c->oy, c->ox + c->w, c->oy + c->h, sdf_all, NULL, p);
}

static float sdf_circle(float x, float y, const float *a) {
    return sqrtf((x - a[0]) * (x - a[0]) + (y - a[1]) * (y - a[1])) - a[2];
}

void pt_circle(pt_canvas_t *c, float cx, float cy, float r, const pt_paint_t *p) {
    float a[3] = {cx, cy, r};
    raster(c, cx - r, cy - r, cx + r, cy + r, sdf_circle, a, p);
}

/* a: cx cy rm hw start sweep */
static float sdf_arc(float x, float y, const float *a) {
    float dx = x - a[0], dy = y - a[1];
    float d = fabsf(sqrtf(dx * dx + dy * dy) - a[2]) - a[3];
    if (a[5] >= 360) return d;
    float ang = atan2f(dy, dx) * 180.0f / (float)M_PI - a[4];
    while (ang < 0) ang += 360;
    while (ang >= 360) ang -= 360;
    if (ang <= a[5]) return d;
    /* outside the sweep: distance to the nearer butt end, approximated along the circle */
    float off = fminf(ang - a[5], 360 - ang) * (float)M_PI / 180.0f * a[2];
    return fmaxf(d, off);
}

void pt_arc(pt_canvas_t *c, float cx, float cy, float rm, float w, float start_deg, float sweep_deg,
            const pt_paint_t *p) {
    float a[6] = {cx, cy, rm, w / 2, start_deg, sweep_deg};
    float R = rm + w / 2;
    raster_ex(c, cx - R, cy - R, cx + R, cy + R, sdf_arc, a, p, sweep_deg >= 360);
}

/* a: x0 y0 x1 y1 hw 1/l2 */
static float sdf_line(float x, float y, const float *a) {
    float px = x - a[0], py = y - a[1], bx = a[2] - a[0], by = a[3] - a[1];
    float h = (px * bx + py * by) * a[5];
    h = h < 0 ? 0 : h > 1 ? 1 : h;
    float dx = px - bx * h, dy = py - by * h;
    return sqrtf(dx * dx + dy * dy) - a[4];
}

void pt_line(pt_canvas_t *c, float x0, float y0, float x1, float y1, float w, const pt_paint_t *p) {
    float l2 = (x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0);
    float a[6] = {x0, y0, x1, y1, w / 2, l2 > 0 ? 1 / l2 : 0};
    float hw = w / 2;
    raster(c, fminf(x0, x1) - hw, fminf(y0, y1) - hw, fmaxf(x0, x1) + hw, fmaxf(y0, y1) + hw, sdf_line, a, p);
}

/* a: cx cy hw hh rad cos sin */
static float sdf_rrect(float x, float y, const float *a) {
    float dx = x - a[0], dy = y - a[1];
    float lx = dx * a[5] + dy * a[6], ly = -dx * a[6] + dy * a[5]; /* into the rect's frame */
    float qx = fabsf(lx) - a[2] + a[4], qy = fabsf(ly) - a[3] + a[4];
    float ox = fmaxf(qx, 0), oy = fmaxf(qy, 0);
    return sqrtf(ox * ox + oy * oy) + fminf(fmaxf(qx, qy), 0) - a[4];
}

void pt_rrect(pt_canvas_t *c, float cx, float cy, float hw, float hh, float rad, float deg, const pt_paint_t *p) {
    float t = deg * (float)M_PI / 180.0f;
    float a[7] = {cx, cy, hw, hh, rad, cosf(t), sinf(t)};
    float R = sqrtf(hw * hw + hh * hh);
    raster(c, cx - R, cy - R, cx + R, cy + R, sdf_rrect, a, p);
}
