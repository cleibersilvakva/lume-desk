#include "plasma.h"

#include <math.h>
#include <string.h>

#include "esp_heap_caps.h"

/* {pos, r, g, b}, the last stop wraps to the first (pos 256) */
static const uint8_t STOPS[PAL_COUNT][7][4] = {
    [PAL_AURORA] = {{0, 6, 34, 46}, {64, 18, 130, 150}, {112, 61, 214, 198}, {150, 170, 236, 140}, {200, 26, 110, 132}, {255, 6, 34, 46}},
    [PAL_BRASA] = {{0, 44, 14, 8}, {70, 176, 72, 28}, {118, 255, 170, 72}, {168, 240, 104, 64}, {218, 96, 30, 24}, {255, 44, 14, 8}},
    [PAL_ALERTA] = {{0, 52, 8, 18}, {80, 204, 44, 56}, {128, 255, 120, 100}, {186, 176, 32, 56}, {255, 52, 8, 18}},
    [PAL_CEU] = {{0, 10, 22, 58}, {80, 22, 64, 118}, {136, 52, 132, 158}, {184, 226, 160, 96}, {228, 38, 56, 108}, {255, 10, 22, 58}},
    [PAL_NEVOA] = {{0, 34, 40, 52}, {80, 58, 70, 86}, {140, 96, 110, 126}, {190, 150, 160, 170}, {230, 70, 82, 98}, {255, 34, 40, 52}},
};
static const int N_STOPS[PAL_COUNT] = {6, 6, 5, 6, 6};

static uint16_t rgb565(float r, float g, float b) {
    int R = (int)(r + 0.5f), G = (int)(g + 0.5f), B = (int)(b + 0.5f);
    R = R > 255 ? 255 : R, G = G > 255 ? 255 : G, B = B > 255 ? 255 : B;
    return (uint16_t)(((R & 0xF8) << 8) | ((G & 0xFC) << 3) | (B >> 3));
}

static void build_lut(plasma_t *p) {
    const uint8_t (*s)[4] = STOPS[p->pal];
    int n = N_STOPS[p->pal];
    for (int i = 0; i < 256; i++) {
        int k = 0;
        while (k < n - 2 && i > s[k + 1][0]) k++;
        float t = (float)(i - s[k][0]) / (float)(s[k + 1][0] - s[k][0] ? s[k + 1][0] - s[k][0] : 1);
        if (t > 1) t = 1;
        float r = s[k][1] + (s[k + 1][1] - s[k][1]) * t;
        float g = s[k][2] + (s[k + 1][2] - s[k][2]) * t;
        float b = s[k][3] + (s[k + 1][3] - s[k][3]) * t;
        for (int bd = 0; bd < p->n_bands; bd++) {
            float f = p->n_bands > 1 ? p->shade0 + (p->shade1 - p->shade0) * bd / (p->n_bands - 1) : p->shade0;
            p->lut[bd][i] = rgb565(r * f, g * f, b * f);
        }
    }
}

plasma_t *plasma_create(lv_obj_t *parent, int w, int h, int half, int radius, uint32_t bg_rgb, float shade0,
                        float shade1, int n_bands, plasma_pal_t pal, float seed) {
    plasma_t *p = heap_caps_calloc(1, sizeof(plasma_t), MALLOC_CAP_SPIRAM);
    p->w = w, p->h = h, p->half = half, p->n_bands = n_bands, p->shade0 = shade0, p->shade1 = shade1;
    p->pal = pal, p->off = seed, p->last = -1;
    int pw = w >> half, ph = h >> half;
    p->idx = heap_caps_malloc(pw * ph, MALLOC_CAP_SPIRAM);
    p->band = heap_caps_malloc(w, MALLOC_CAP_SPIRAM);
    p->buf = heap_caps_malloc(w * h * 2, MALLOC_CAP_SPIRAM);
    p->lut = heap_caps_malloc(sizeof(uint16_t) * 256 * n_bands, MALLOC_CAP_SPIRAM);
    float sc = (float)(1 << half) * 0.25f; /* pattern scale: same blob size as the 1/4-res preview */
    for (int y = 0; y < ph; y++)
        for (int x = 0; x < pw; x++) {
            float X = x * sc, Y = y * sc;
            float v = sinf(X / 9) + sinf(Y / 6.5f) + sinf((X + Y) / 12) +
                      sinf(sqrtf((X - 50) * (X - 50) + (Y - 18) * (Y - 18)) / 6);
            p->idx[y * pw + x] = (uint8_t)((int)((v + 4) / 8 * 255) & 255);
        }
    for (int x = 0; x < w; x++) p->band[x] = (uint8_t)(n_bands > 1 ? x * n_bands / w : 0);
    if (radius > 0) {
        p->alpha = heap_caps_malloc(w * h, MALLOC_CAP_SPIRAM);
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) {
                float cx = x + 0.5f, cy = y + 0.5f, dx = 0, dy = 0;
                if (cx < radius) dx = radius - cx;
                else if (cx > w - radius) dx = cx - (w - radius);
                if (cy < radius) dy = radius - cy;
                else if (cy > h - radius) dy = cy - (h - radius);
                float d = sqrtf(dx * dx + dy * dy) - radius + 0.5f;
                float a = d <= 0 ? 1 : d >= 1 ? 0 : 1 - d;
                p->alpha[y * w + x] = (uint8_t)(a * 255);
            }
    }
    build_lut(p);
    p->canvas = lv_canvas_create(parent);
    lv_canvas_set_buffer(p->canvas, p->buf, w, h, LV_COLOR_FORMAT_RGB565);
    lv_obj_set_user_data(p->canvas, (void *)(uintptr_t)bg_rgb);
    plasma_step(p, 0);
    return p;
}

void plasma_set_pal(plasma_t *p, plasma_pal_t pal) {
    if (p->pal == pal) return;
    p->pal = pal;
    build_lut(p);
    p->last = -1;
}

static inline uint16_t mix565(uint16_t a, uint16_t b, int t) { /* t/255 of a over b */
    int r = (((a >> 11) & 31) * t + ((b >> 11) & 31) * (255 - t)) / 255;
    int g = (((a >> 5) & 63) * t + ((b >> 5) & 63) * (255 - t)) / 255;
    int bl = ((a & 31) * t + (b & 31) * (255 - t)) / 255;
    return (uint16_t)((r << 11) | (g << 5) | bl);
}

void plasma_step(plasma_t *p, uint32_t dt_ms) {
    p->off += p->speed * dt_ms / 16.7f;
    if (p->off >= 256) p->off -= 256;
    int o = (int)p->off;
    if (o == p->last) return;
    p->last = o;
    uint32_t bg = (uint32_t)(uintptr_t)lv_obj_get_user_data(p->canvas);
    uint16_t bg565 = rgb565((bg >> 16) & 0xFF, (bg >> 8) & 0xFF, bg & 0xFF);
    int pw = p->w >> p->half;
    for (int y = 0; y < p->h; y++) {
        const uint8_t *ir = p->idx + (y >> p->half) * pw;
        uint16_t *row = p->buf + y * p->w;
        const uint8_t *ar = p->alpha ? p->alpha + y * p->w : NULL;
        for (int x = 0; x < p->w; x++) {
            uint16_t c = p->lut[p->band[x]][(uint8_t)(ir[x >> p->half] + o)];
            if (ar && ar[x] != 255) c = ar[x] ? mix565(c, bg565, ar[x]) : bg565;
            row[x] = c;
        }
    }
    lv_obj_invalidate(p->canvas);
}

void plasma_destroy(plasma_t *p) {
    if (!p) return;
    lv_obj_delete(p->canvas);
    heap_caps_free(p->idx);
    heap_caps_free(p->band);
    heap_caps_free(p->buf);
    heap_caps_free(p->lut);
    heap_caps_free(p->alpha);
    heap_caps_free(p);
}
