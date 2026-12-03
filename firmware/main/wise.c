/*
 * The three pages after the "Wise" dashboard shot (Halo Lab): graphite base, rounded cards, one yellow card and
 * one light-gray card per page, outlined pills, a yellow hatched bar with a value bubble for "now".
 *   E1 grid     yellow CPU ring + RAM/disk legend | cover with pill controls
 *               gray clock with day tiles          | notifications, or the hatched hourly forecast
 *   E2 charts   ringed-pattern clock | yellow music / wide system card with the CPU wave over the RAM line /
 *               notifications or the forecast with icons
 *   E3 cover    tall cover with the yellow play pill, gray card with three rings | yellow clock /
 *               notifications or now + an hourly bar list
 * Layouts match the canvas mock-ups (480x480, 12 px margins, 10 px gaps, 22 px radius).
 */
#include "wise.h"

#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>

#include "esp_heap_caps.h"
#include "paint.h"
#include "ui.h"
#include "wicon.h"

#define BG 0x1F2023
#define DARK 0x2C2D32
#define DARK2 0x34353B
#define YEL 0xFFEE6E
#define GRAY 0xDADADC
#define INK 0x17181B
#define TEXT 0xF2F2F0
#define MUTED 0x9C9DA3
#define OUTLINE 0x5A5B5F    /* white 22 % over DARK */
#define YEL_TRACK 0xCCBF5C  /* ink 22 % over yellow */
#define YEL_LINE 0xDCCE62   /* ink 15 % over yellow */
#define YEL_EDGE 0xC4B85A   /* ink 25 % over yellow */
#define GRAY_EDGE 0xA9A9AC  /* ink 25 % over gray */
#define GRAY_TRACK 0xBDBDBF /* ink 15 % over gray */
#define BUBBLE 0xC9C3F5
#define R 22
#define NONE 0xFFFFFFFF
#define HOURS 6
#define WAVE_N 9

typedef struct {
    lv_obj_t *root, *av, *ini, *meta, *time, *msg;
} nrow_t;

typedef struct {
    lv_obj_t *col, *icon, *val, *bar, *hatch, *hour;
    pt_canvas_t ic;
    uint8_t *hpx;
} fcol_t;

/* a cover slot: the received cover is scaled to the slot once, with the bottom fade and the rounded corners
 * baked in, so a frame only copies pixels (scaling, a fade layer and clip_corner cost ~80 ms a frame) */
typedef struct {
    lv_obj_t *img, *note, *fade;
    lv_image_dsc_t dsc;
    uint8_t *px;
    int w, h, fade_from;
} cover_t;

static struct {
    lv_event_cb_t on_clear;
    cover_t e1c, e3c;
    /* E1 */
    lv_obj_t *e1_ring, *e1_cpu, *e1_ram, *e1_disk;
    lv_obj_t *e1_cover, *e1_artist, *e1_title, *e1_play;
    lv_obj_t *e1_tiles[3], *e1_tday[3], *e1_tnum[3], *e1_time, *e1_link_sym, *e1_link, *e1_link2;
    lv_obj_t *e1_nview, *e1_count, *e1_empty, *e1_wview, *e1_city, *e1_rain, *e1_detail;
    nrow_t e1_rows[3];
    fcol_t e1_fc[HOURS];
    /* E2 */
    lv_obj_t *e2_date, *e2_via, *e2_time;
    lv_obj_t *e2_title, *e2_artist, *e2_play;
    lv_obj_t *e2_cpu, *e2_ram, *e2_wave_cpu, *e2_wave_ram, *e2_dot;
    lv_obj_t *e2_nview, *e2_empty, *e2_wview, *e2_head, *e2_rain;
    nrow_t e2_rows[3];
    fcol_t e2_fc[HOURS];
    lv_point_precise_t wave_cpu[(WAVE_N - 1) * 8 + 1], wave_ram[(WAVE_N - 1) * 8 + 1];
    int hist_cpu[WAVE_N], hist_ram[WAVE_N];
    bool hist_ok;
    /* E3 */
    lv_obj_t *e3_cover, *e3_title, *e3_artist, *e3_play;
    lv_obj_t *e3_arc[3], *e3_pct[3], *e3_link_sym;
    lv_obj_t *e3_via, *e3_time, *e3_tiles[3], *e3_tday[3], *e3_tnum[3];
    lv_obj_t *e3_nview, *e3_count, *e3_empty, *e3_wview, *e3_rain, *e3_temp, *e3_cond, *e3_icon;
    lv_obj_t *e3_hl[5], *e3_hi[5], *e3_ht[5], *e3_htrack[5], *e3_hfill[5], *e3_hhatch[5];
    pt_canvas_t e3_ic_big, e3_ic[5];
    uint8_t *e3_hpx[5];
    nrow_t e3_rows[4];
    /* data */
    bool has_weather, playing, music_on;
    int now_t, h_t[HOURS], notif_total;
    bool h_ok[HOURS];
    char h_label[HOURS][8], h_kind[HOURS][12], now_kind[12], cond[48], detail[96], city[32];
} w;

/* ---- helpers ----------------------------------------------------------------------------------------------- */

static lv_obj_t *box(lv_obj_t *p, int x, int y, int wd, int h, uint32_t color, int radius) {
    lv_obj_t *o = lv_obj_create(p);
    lv_obj_remove_style_all(o);
    lv_obj_set_pos(o, x, y);
    lv_obj_set_size(o, wd, h);
    if (color != NONE) {
        lv_obj_set_style_bg_color(o, lv_color_hex(color), 0);
        lv_obj_set_style_bg_opa(o, LV_OPA_COVER, 0);
    }
    lv_obj_set_style_radius(o, radius, 0);
    lv_obj_remove_flag(o, LV_OBJ_FLAG_SCROLLABLE | LV_OBJ_FLAG_CLICKABLE);
    return o;
}

static lv_obj_t *card(lv_obj_t *p, int x, int y, int wd, int h, uint32_t color) {
    return box(p, x, y, wd, h, color, R);
}


static lv_obj_t *txt(lv_obj_t *p, bool bold, int px, uint32_t color, const char *s) {
    lv_obj_t *l = lv_label_create(p);
    lv_obj_set_style_text_font(l, ui_font(bold, px), 0);
    lv_obj_set_style_text_color(l, lv_color_hex(color), 0);
    lv_label_set_text(l, s);
    return l;
}

static lv_obj_t *txt_at(lv_obj_t *p, bool bold, int px, uint32_t color, const char *s, int x, int y) {
    lv_obj_t *l = txt(p, bold, px, color, s);
    lv_obj_set_pos(l, x, y);
    return l;
}

/* one line, "..." past wd */
static lv_obj_t *txt_line(lv_obj_t *p, bool bold, int px, uint32_t color, int x, int y, int wd) {
    lv_obj_t *l = txt_at(p, bold, px, color, "", x, y);
    lv_label_set_long_mode(l, LV_LABEL_LONG_DOT);
    lv_obj_set_size(l, wd, lv_font_get_line_height(ui_font(bold, px)));
    return l;
}

static void set(lv_obj_t *l, const char *s) {
    if (strcmp(lv_label_get_text(l), s)) lv_label_set_text(l, s);
}

static void show(lv_obj_t *o, bool on) {
    if (on) lv_obj_remove_flag(o, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_add_flag(o, LV_OBJ_FLAG_HIDDEN);
}

/* label in a pill with a 1 px outline */
static lv_obj_t *pill(lv_obj_t *p, int px, uint32_t color, uint32_t edge, lv_opa_t edge_opa, int h, const char *s) {
    lv_obj_t *l = txt(p, false, px, color, s);
    lv_obj_set_style_border_color(l, lv_color_hex(edge), 0);
    lv_obj_set_style_border_opa(l, edge_opa, 0);
    lv_obj_set_style_border_width(l, 1, 0);
    lv_obj_set_style_radius(l, h / 2, 0);
    lv_obj_set_style_pad_hor(l, 13, 0);
    lv_obj_set_style_pad_top(l, (h - 2 - lv_font_get_line_height(ui_font(false, px))) / 2, 0);
    lv_obj_set_height(l, h);
    return l;
}

static void on_media(lv_event_t *e) { ui_media((const char *)lv_event_get_user_data(e)); }

static lv_obj_t *button(lv_obj_t *p, int x, int y, int wd, int h, uint32_t bg, lv_opa_t bg_opa, uint32_t edge,
                        lv_opa_t edge_opa, const char *cmd) {
    lv_obj_t *b = lv_button_create(p);
    lv_obj_remove_style_all(b);
    lv_obj_set_pos(b, x, y);
    lv_obj_set_size(b, wd, h);
    lv_obj_set_style_radius(b, h / 2, 0);
    lv_obj_set_style_bg_color(b, lv_color_hex(bg), 0);
    lv_obj_set_style_bg_opa(b, bg_opa, 0);
    if (edge != NONE) {
        lv_obj_set_style_border_color(b, lv_color_hex(edge), 0);
        lv_obj_set_style_border_opa(b, edge_opa, 0);
        lv_obj_set_style_border_width(b, 1, 0);
    }
    lv_obj_set_style_opa(b, 170, LV_STATE_PRESSED);
    if (cmd) lv_obj_add_event_cb(b, on_media, LV_EVENT_CLICKED, (void *)cmd);
    return b;
}

/* round prev/next with the symbol centred */
static lv_obj_t *round_btn(lv_obj_t *p, int x, int y, uint32_t bg, lv_opa_t bg_opa, uint32_t edge, lv_opa_t edge_opa,
                           uint32_t fg, const char *sym, const char *cmd) {
    lv_obj_t *b = button(p, x, y, 40, 40, bg, bg_opa, edge, edge_opa, cmd);
    lv_obj_t *l = lv_label_create(b);
    lv_obj_set_style_text_font(l, &lv_font_montserrat_14, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(fg), 0);
    lv_label_set_text(l, sym);
    lv_obj_center(l);
    return b;
}

/* play/pause pill; returns its label (symbol + optional word) */
static lv_obj_t *play_btn(lv_obj_t *p, int x, int y, int wd, int h, uint32_t bg, uint32_t fg) {
    lv_obj_t *b = button(p, x, y, wd, h, bg, LV_OPA_COVER, NONE, 0, "toggle");
    lv_obj_t *l = txt(b, true, 14, fg, LV_SYMBOL_PLAY);
    lv_obj_center(l);
    return l;
}

/* "Ter / 1" tiles; the middle one (today) filled */
static void tiles_create(lv_obj_t *p, int x, int y, int tw, int th, bool on_yellow, lv_obj_t **tile, lv_obj_t **day,
                         lv_obj_t **num) {
    for (int i = 0; i < 3; i++) {
        bool today = i == 1;
        uint32_t edge = on_yellow ? YEL_EDGE : GRAY_EDGE;
        tile[i] = box(p, x + i * (tw + 8), y, tw, th, today ? (on_yellow ? INK : YEL) : NONE, 14);
        if (!today) {
            lv_obj_set_style_border_color(tile[i], lv_color_hex(edge), 0);
            lv_obj_set_style_border_width(tile[i], 1, 0);
        }
        uint32_t fg = today && on_yellow ? YEL : INK;
        day[i] = txt(tile[i], false, 12, fg, "");
        lv_obj_set_style_opa(day[i], 200, 0);
        lv_obj_align(day[i], LV_ALIGN_CENTER, 0, -10);
        num[i] = txt(tile[i], true, 18, fg, "");
        lv_obj_align(num[i], LV_ALIGN_CENTER, 0, 10);
    }
}

static void tiles_set(lv_obj_t **tile, lv_obj_t **day, lv_obj_t **num, const char *days) {
    char buf[48];
    snprintf(buf, sizeof(buf), "%s", days);
    char *part[3] = {0}, *save = NULL;
    int n = 0;
    for (char *t = strtok_r(buf, "|", &save); t && n < 3; t = strtok_r(NULL, "|", &save)) part[n++] = t;
    for (int i = 0; i < 3; i++) {
        show(tile[i], n == 3);
        if (n != 3) continue;
        char *sp = strchr(part[i], ' ');
        if (sp) *sp = 0;
        set(day[i], part[i]);
        set(num[i], sp ? sp + 1 : "");
        lv_obj_align(day[i], LV_ALIGN_CENTER, 0, -10);
        lv_obj_align(num[i], LV_ALIGN_CENTER, 0, 10);
    }
}

static lv_obj_t *ring(lv_obj_t *p, int x, int y, int size, int width, uint32_t fg, uint32_t track) {
    lv_obj_t *a = lv_arc_create(p);
    lv_obj_remove_style_all(a);
    lv_obj_remove_flag(a, LV_OBJ_FLAG_CLICKABLE); /* a drag on it must swipe the page, not move the value */
    lv_obj_set_pos(a, x, y);
    lv_obj_set_size(a, size, size);
    lv_arc_set_rotation(a, 270);
    lv_arc_set_bg_angles(a, 0, 360);
    lv_arc_set_range(a, 0, 100);
    lv_arc_set_value(a, 0);
    lv_obj_set_style_arc_width(a, width, LV_PART_MAIN);
    lv_obj_set_style_arc_color(a, lv_color_hex(track), LV_PART_MAIN);
    lv_obj_set_style_arc_opa(a, LV_OPA_COVER, LV_PART_MAIN);
    lv_obj_set_style_arc_width(a, width, LV_PART_INDICATOR);
    lv_obj_set_style_arc_color(a, lv_color_hex(fg), LV_PART_INDICATOR);
    lv_obj_set_style_arc_opa(a, LV_OPA_COVER, LV_PART_INDICATOR);
    lv_obj_set_style_arc_rounded(a, true, LV_PART_INDICATOR);
    return a;
}

/* 0..1: how much of pixel (x, y) lies inside a w x h rectangle with corners of radius r */
static float corner_cover(int x, int y, int wd, int h, int r) {
    float cx = x < r ? r : x >= wd - r ? wd - r : -1, cy = y < r ? r : y >= h - r ? h - r : -1;
    if (cx < 0 || cy < 0) return 1;
    float d = sqrtf((x + 0.5f - cx) * (x + 0.5f - cx) + (y + 0.5f - cy) * (y + 0.5f - cy));
    return d <= r - 0.5f ? 1 : d >= r + 0.5f ? 0 : r + 0.5f - d;
}

static inline uint16_t mix565(uint16_t a, uint32_t rgb, int k) { /* a toward rgb by k/255 */
    int r = (a >> 11) << 3, g = ((a >> 5) & 63) << 2, b = (a & 31) << 3;
    r += (((int)(rgb >> 16) & 255) - r) * k / 255;
    g += (((int)(rgb >> 8) & 255) - g) * k / 255;
    b += (((int)rgb & 255) - b) * k / 255;
    return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

/* cover-fit the square source into the slot (bilinear), darken the bottom, round the corners onto the page bg */
static void cover_bake(cover_t *cv, const lv_image_dsc_t *src) {
    const uint16_t *sp = (const uint16_t *)src->data;
    int sw = src->header.w, sh = src->header.h, sst = src->header.stride / 2;
    float sc = fmaxf((float)cv->w / sw, (float)cv->h / sh);
    float ox = (sw - cv->w / sc) / 2, oy = (sh - cv->h / sc) / 2;
    uint16_t *dp = (uint16_t *)cv->px;
    for (int y = 0; y < cv->h; y++) {
        float fy = oy + (y + 0.5f) / sc - 0.5f;
        int y0 = fy < 0 ? 0 : (int)fy, y1 = y0 + 1 < sh ? y0 + 1 : sh - 1;
        int wy = (int)((fy - y0) * 256);
        wy = wy < 0 ? 0 : wy > 256 ? 256 : wy;
        int fade = y < cv->fade_from ? 0 : 215 * (y - cv->fade_from) / (cv->h - cv->fade_from);
        for (int x = 0; x < cv->w; x++) {
            float fx = ox + (x + 0.5f) / sc - 0.5f;
            int x0 = fx < 0 ? 0 : (int)fx, x1 = x0 + 1 < sw ? x0 + 1 : sw - 1;
            int wx = (int)((fx - x0) * 256);
            wx = wx < 0 ? 0 : wx > 256 ? 256 : wx;
            uint16_t p[4] = {sp[y0 * sst + x0], sp[y0 * sst + x1], sp[y1 * sst + x0], sp[y1 * sst + x1]};
            int ch[3];
            for (int k = 0; k < 3; k++) {
                int sh_ = k == 0 ? 11 : k == 1 ? 5 : 0, m = k == 1 ? 63 : 31;
                int a = (p[0] >> sh_) & m, b = (p[1] >> sh_) & m, c = (p[2] >> sh_) & m, d = (p[3] >> sh_) & m;
                int top = a * (256 - wx) + b * wx, bot = c * (256 - wx) + d * wx;
                ch[k] = (top * (256 - wy) + bot * wy + (1 << 15)) >> 16;
            }
            uint16_t v = (uint16_t)((ch[0] << 11) | (ch[1] << 5) | ch[2]);
            if (fade) v = mix565(v, 0x141416, fade);
            float cov = corner_cover(x, y, cv->w, cv->h, R);
            if (cov < 1) v = mix565(v, BG, (int)((1 - cov) * 255));
            dp[y * cv->w + x] = v;
        }
    }
}

/* cover slot: placeholder gradient + note (with its fade) until a cover arrives */
static void cover_create(cover_t *cv, lv_obj_t *c, int wd, int h, int fade_from) {
    cv->w = wd, cv->h = h, cv->fade_from = fade_from;
    lv_obj_set_style_bg_color(c, lv_color_hex(0x8F897F), 0);
    lv_obj_set_style_bg_grad_color(c, lv_color_hex(0x2E2C2A), 0);
    lv_obj_set_style_bg_grad_dir(c, LV_GRAD_DIR_VER, 0);
    cv->note = lv_label_create(c);
    lv_obj_set_style_text_font(cv->note, &lv_font_montserrat_24, 0);
    lv_obj_set_style_text_color(cv->note, lv_color_hex(0xD9D3CA), 0);
    lv_label_set_text(cv->note, LV_SYMBOL_AUDIO);
    lv_obj_align(cv->note, LV_ALIGN_CENTER, 0, -30);
    cv->px = heap_caps_malloc(wd * h * 2, MALLOC_CAP_SPIRAM);
    cv->dsc = (lv_image_dsc_t){.header = {.magic = LV_IMAGE_HEADER_MAGIC, .cf = LV_COLOR_FORMAT_RGB565,
                                          .w = wd, .h = h, .stride = wd * 2},
                               .data = cv->px, .data_size = wd * h * 2};
    cv->img = lv_image_create(c);
    lv_obj_set_pos(cv->img, 0, 0);
    show(cv->img, false);
    /* its own rounded bottom corners: the card no longer clips */
    cv->fade = box(c, 0, fade_from, wd, h - fade_from, 0x141416, R);
    lv_obj_set_style_bg_main_opa(cv->fade, 0, 0);
    lv_obj_set_style_bg_grad_opa(cv->fade, 215, 0);
    lv_obj_set_style_bg_grad_color(cv->fade, lv_color_hex(0x141416), 0);
    lv_obj_set_style_bg_grad_dir(cv->fade, LV_GRAD_DIR_VER, 0);
}

static void cover_set(cover_t *cv, const lv_image_dsc_t *src) {
    bool on = src && cv->px;
    if (on) {
        cover_bake(cv, src);
        lv_image_set_src(cv->img, &cv->dsc);
        lv_obj_invalidate(cv->img);
    }
    show(cv->img, on);
    show(cv->note, !on);
    show(cv->fade, !on);
}

static uint32_t app_color(const char *app) {
    static const uint32_t pal[] = {0xC9B6F2, 0xF2B6A8, 0xF2D3A8, 0xA8D8F2, 0xB6E8B8, 0xF2E6A8, 0xF2B6D8};
    uint32_t h = 5381;
    for (const char *p = app; *p; p++) h = h * 33 + (uint8_t)*p;
    return pal[h % (sizeof(pal) / sizeof(pal[0]))];
}

static void nrow_create(nrow_t *r, lv_obj_t *p, int x, int y, int wd) {
    r->root = box(p, x, y, wd, 34, NONE, 0);
    r->av = box(r->root, 0, 1, 32, 32, 0xC9B6F2, 10);
    r->ini = txt(r->av, true, 13, INK, "");
    lv_obj_center(r->ini);
    r->time = txt(r->root, false, 12, MUTED, "");
    lv_obj_align(r->time, LV_ALIGN_TOP_RIGHT, 0, -1);
    r->meta = txt_line(r->root, false, 12, MUTED, 42, -1, wd - 42 - 40);
    r->msg = txt_line(r->root, true, 14, TEXT, 42, 15, wd - 42);
    show(r->root, false);
}

static void nrow_set(nrow_t *r, const wise_notif_t *n) {
    show(r->root, n != NULL);
    if (!n) return;
    const char *app = n->app[0] ? n->app : "Sistema";
    lv_obj_set_style_bg_color(r->av, lv_color_hex(app_color(app)), 0);
    char ini[5] = {0};
    unsigned char c0 = (unsigned char)app[0];
    int len = c0 >= 0xF0 ? 4 : c0 >= 0xE0 ? 3 : c0 >= 0xC0 ? 2 : 1;
    memcpy(ini, app, len);
    if (len == 1 && ini[0] >= 'a' && ini[0] <= 'z') ini[0] -= 32;
    set(r->ini, ini);
    lv_obj_center(r->ini);
    set(r->time, n->time);
    lv_obj_align(r->time, LV_ALIGN_TOP_RIGHT, 0, -1);
    char meta[180];
    if (n->title[0] && strcmp(n->title, app)) snprintf(meta, sizeof(meta), "%s · %s", app, n->title);
    else snprintf(meta, sizeof(meta), "%s", app);
    set(r->meta, meta);
    set(r->msg, n->body[0] ? n->body : (n->title[0] ? n->title : app));
}

/* yellow count badge that clears the list on tap: "3 ×" */
static lv_obj_t *count_badge(lv_obj_t *p) {
    lv_obj_t *b = button(p, 0, 0, LV_SIZE_CONTENT, 26, YEL, LV_OPA_COVER, NONE, 0, NULL);
    lv_obj_set_style_pad_hor(b, 10, 0);
    lv_obj_add_event_cb(b, w.on_clear, LV_EVENT_CLICKED, NULL);
    lv_obj_t *l = txt(b, true, 12, INK, "0");
    lv_obj_center(l);
    lv_obj_align(b, LV_ALIGN_TOP_RIGHT, -14, 12);
    return l;
}

/* ---- hatched bars and weather icons ------------------------------------------------------------------------ */

static void hatch_paint(lv_obj_t *cv, uint8_t *px, int wd, int h, int rad, uint32_t gap) {
    const uint8_t yr = YEL >> 16, yg = (YEL >> 8) & 255, yb = YEL & 255;
    const uint8_t gr = gap >> 16, gg = (gap >> 8) & 255, gb = gap & 255;
    for (int y = 0; y < h; y++)
        for (int x = 0; x < wd; x++) {
            float cov = 1;
            float cx = x < rad ? rad : x >= wd - rad ? wd - rad - 1 : x;
            float cy = y < rad ? rad : y >= h - rad ? h - rad - 1 : y;
            if (cx != x || cy != y) {
                float dx = x - cx, dy = y - cy, d = __builtin_sqrtf(dx * dx + dy * dy);
                cov = rad + 0.5f - d;
                cov = cov < 0 ? 0 : cov > 1 ? 1 : cov;
            }
            bool stripe = (x + y) % 7 < 5;
            uint8_t *o = px + (y * wd + x) * 4;
            o[0] = stripe ? yb : gb, o[1] = stripe ? yg : gg, o[2] = stripe ? yr : gr, o[3] = (uint8_t)(cov * 255);
        }
    lv_canvas_set_buffer(cv, px, wd, h, LV_COLOR_FORMAT_ARGB8888);
    lv_obj_invalidate(cv);
}

static lv_obj_t *icon_create(lv_obj_t *p, pt_canvas_t *c, int size) {
    c->w = c->h = size;
    c->ox = c->oy = 0;
    c->px = heap_caps_calloc(1, size * size * 4, MALLOC_CAP_SPIRAM);
    lv_obj_t *cv = lv_canvas_create(p);
    lv_canvas_set_buffer(cv, c->px, size, size, LV_COLOR_FORMAT_ARGB8888);
    return cv;
}

/* repaint only when the kind changed: painting is a few ms per icon */
static void icon_set(lv_obj_t *cv, pt_canvas_t *c, const char *kind) {
    static struct {
        pt_canvas_t *c;
        wkind_t k;
    } last[16];
    wkind_t k = wicon_kind(kind);
    int i = 0;
    while (i < 16 && last[i].c && last[i].c != c) i++;
    if (i < 16 && last[i].c == c && last[i].k == k) return;
    if (i < 16) last[i].c = c, last[i].k = k;
    wicon_paint(c, k, 0);
    lv_obj_invalidate(cv);
}

#define BAR_MAX 80

/* one forecast column: [icon] value-or-bubble, bar, hour label; bars grow from a common baseline */
static void fcol_create(fcol_t *f, lv_obj_t *p, int x, int bottom, int cw, int bw, bool with_icon) {
    f->col = box(p, x, 0, cw, bottom, NONE, 0);
    f->hour = txt(f->col, false, 11, MUTED, "");
    f->bar = box(f->col, (cw - bw) / 2, 0, bw, 10, DARK2, 8);
    f->hatch = lv_canvas_create(f->col);
    f->hpx = heap_caps_calloc(1, bw * BAR_MAX * 4, MALLOC_CAP_SPIRAM);
    show(f->hatch, false);
    f->val = txt(f->col, false, 12, MUTED, "");
    lv_obj_set_style_radius(f->val, 6, 0);
    lv_obj_set_style_pad_hor(f->val, 6, 0);
    lv_obj_set_style_pad_ver(f->val, 2, 0);
    f->icon = with_icon ? icon_create(f->col, &f->ic, 24) : NULL;
    show(f->col, false);
}

static void fcol_set(fcol_t *f, int i, int bar_h, const char *hour, int temp, const char *kind, int bottom, int cw,
                     int bw) {
    show(f->col, true);
    bool now = i == 0;
    set(f->hour, hour);
    lv_obj_set_style_text_color(f->hour, lv_color_hex(now ? YEL : MUTED), 0);
    lv_obj_update_layout(f->hour);
    int hy = bottom - lv_obj_get_height(f->hour);
    lv_obj_set_pos(f->hour, (cw - lv_obj_get_width(f->hour)) / 2, hy);
    int by = hy - 5 - bar_h;
    lv_obj_set_pos(f->bar, (cw - bw) / 2, by);
    lv_obj_set_height(f->bar, bar_h);
    show(f->bar, !now);
    show(f->hatch, now);
    if (now) {
        hatch_paint(f->hatch, f->hpx, bw, bar_h, 8, DARK);
        lv_obj_set_pos(f->hatch, (cw - bw) / 2, by);
    }
    lv_label_set_text_fmt(f->val, "%d°", temp);
    lv_obj_set_style_text_font(f->val, ui_font(now, now ? 11 : 12), 0);
    lv_obj_set_style_text_color(f->val, lv_color_hex(now ? INK : MUTED), 0);
    lv_obj_set_style_bg_color(f->val, lv_color_hex(BUBBLE), 0);
    lv_obj_set_style_bg_opa(f->val, now ? LV_OPA_COVER : 0, 0);
    lv_obj_update_layout(f->val);
    int vy = by - 5 - lv_obj_get_height(f->val);
    lv_obj_set_pos(f->val, (cw - lv_obj_get_width(f->val)) / 2, vy);
    if (f->icon) {
        icon_set(f->icon, &f->ic, kind);
        lv_obj_set_pos(f->icon, (cw - 24) / 2, vy - 4 - 24);
    }
}

/* columns now + 5 hours across [x0, x0 + wd]; bar heights between 40 % and 100 % of bar_max */
static void forecast_layout(fcol_t *fc, int x0, int wd, int bottom, int cw, int bw, int bar_max) {
    int temps[HOURS], n = 0;
    const char *labels[HOURS], *kinds[HOURS];
    temps[n] = w.now_t, labels[n] = "agora", kinds[n++] = w.now_kind;
    for (int i = 0; i < HOURS - 1 && w.h_ok[i]; i++) temps[n] = w.h_t[i], labels[n] = w.h_label[i], kinds[n++] = w.h_kind[i];
    int lo = temps[0], hi = temps[0];
    for (int i = 1; i < n; i++) lo = temps[i] < lo ? temps[i] : lo, hi = temps[i] > hi ? temps[i] : hi;
    lo -= 3;
    if (hi <= lo) hi = lo + 1;
    for (int i = 0; i < HOURS; i++) {
        if (i >= n) {
            show(fc[i].col, false);
            continue;
        }
        int h = bar_max * (temps[i] - lo) / (hi - lo);
        if (h < 12) h = 12;
        lv_obj_set_x(fc[i].col, x0 + (n > 1 ? i * (wd - cw) / (n - 1) : 0));
        fcol_set(&fc[i], i, h, labels[i], temps[i], kinds[i], bottom, cw, bw);
    }
}

/* ---- E1 ---------------------------------------------------------------------------------------------------- */

static void e1_create(lv_obj_t *t) {
    lv_obj_t *c = card(t, 12, 12, 223, 230, YEL);
    txt_at(c, true, 16, INK, "Processador", 16, 14);
    lv_obj_t *l = txt(c, false, 12, INK, "agora");
    lv_obj_set_style_opa(l, 160, 0);
    lv_obj_align(l, LV_ALIGN_TOP_RIGHT, -16, 17);
    w.e1_ring = ring(c, (223 - 108) / 2, 46, 108, 9, INK, YEL_TRACK);
    w.e1_cpu = txt(c, false, 30, INK, "--");
    lv_obj_align_to(w.e1_cpu, w.e1_ring, LV_ALIGN_CENTER, 0, 0);
    static const char *names[2] = {"Memória", "Disco"};
    for (int i = 0; i < 2; i++) {
        int y = 164 + i * 26;
        box(c, 16, y + 8, 11, 11, i ? YEL_TRACK : INK, 3);
        txt_at(c, false, 13, INK, names[i], 35, y + 5);
        lv_obj_t *v = txt(c, true, 13, INK, "--");
        lv_obj_align(v, LV_ALIGN_TOP_RIGHT, -16, y + 5);
        if (!i) box(c, 16, y + 26, 191, 1, YEL_LINE, 0);
        if (i) w.e1_disk = v;
        else w.e1_ram = v;
    }

    w.e1_cover = c = card(t, 245, 12, 223, 230, DARK);
    cover_create(&w.e1c, c, 223, 230, 90);
    w.e1_artist = pill(c, 12, TEXT, 0xFFFFFF, 115, 28, "");
    lv_obj_set_pos(w.e1_artist, 14, 14);
    lv_label_set_long_mode(w.e1_artist, LV_LABEL_LONG_DOT);
    lv_obj_set_style_max_width(w.e1_artist, 140, 0);
    l = txt(c, false, 13, YEL, "/ Spotify");
    lv_obj_align(l, LV_ALIGN_TOP_RIGHT, -14, 20);
    w.e1_title = txt_line(c, true, 18, TEXT, 14, 140, 195);
    round_btn(c, 14, 176, 0x141416, 140, 0xFFFFFF, 80, TEXT, LV_SYMBOL_PREV, "prev");
    w.e1_play = play_btn(c, 60, 176, 103, 40, YEL, INK);
    round_btn(c, 169, 176, 0x141416, 140, 0xFFFFFF, 80, TEXT, LV_SYMBOL_NEXT, "next");

    c = card(t, 12, 252, 223, 216, GRAY);
    txt_at(c, true, 16, INK, "Agora", 16, 16);
    lv_obj_t *dot = box(c, 223 - 16 - 32, 12, 32, 32, INK, 16);
    w.e1_link_sym = lv_label_create(dot);
    lv_obj_set_style_text_font(w.e1_link_sym, &lv_font_montserrat_14, 0);
    lv_obj_set_style_text_color(w.e1_link_sym, lv_color_hex(TEXT), 0);
    lv_label_set_text(w.e1_link_sym, LV_SYMBOL_USB);
    lv_obj_center(w.e1_link_sym);
    tiles_create(c, 28, 58, 50, 60, false, w.e1_tiles, w.e1_tday, w.e1_tnum);
    w.e1_time = txt_at(c, false, 42, INK, "--:--", 14, 150);
    lv_obj_set_style_text_letter_space(w.e1_time, -1, 0);
    box(c, 140, 160, 1, 34, GRAY_EDGE, 0);
    w.e1_link = txt_at(c, true, 12, INK, "", 152, 160);
    w.e1_link2 = txt_at(c, false, 12, 0x5C5D62, "", 152, 177);

    c = card(t, 245, 252, 223, 216, DARK);
    w.e1_nview = box(c, 0, 0, 223, 216, NONE, 0);
    txt_at(w.e1_nview, true, 16, TEXT, "Notificações", 16, 16);
    w.e1_count = count_badge(w.e1_nview);
    for (int i = 0; i < 3; i++) nrow_create(&w.e1_rows[i], w.e1_nview, 16, 54 + i * 46, 191);
    w.e1_empty = txt(w.e1_nview, false, 14, MUTED, "Nenhuma notificação");
    lv_obj_align(w.e1_empty, LV_ALIGN_CENTER, 0, 14);
    w.e1_wview = box(c, 0, 0, 223, 216, NONE, 0);
    w.e1_city = txt_at(w.e1_wview, true, 16, TEXT, "", 16, 14);
    w.e1_rain = txt(w.e1_wview, false, 12, MUTED, "");
    w.e1_detail = txt_line(w.e1_wview, false, 12, MUTED, 16, 38, 191);
    for (int i = 0; i < HOURS; i++) fcol_create(&w.e1_fc[i], w.e1_wview, 0, 202, 32, 22, false);
    show(w.e1_wview, false);
}

/* ---- E2 ---------------------------------------------------------------------------------------------------- */

static void pattern_paint(lv_obj_t *c, int wd, int h) {
    pt_canvas_t pc = {.w = wd, .h = h};
    pc.px = heap_caps_calloc(1, wd * h * 4, MALLOC_CAP_SPIRAM);
    if (!pc.px) return;
    pt_paint_t p = pt_flat(0x12FFFFFF);
    for (int y = 0; y <= h + 48; y += 48)
        for (int x = 0; x <= wd + 48; x += 48) {
            pt_arc(&pc, x, y, 24, 1.2f, 0, 360, &p);
            pt_arc(&pc, x + 24, y + 24, 24, 1.2f, 0, 360, &p);
        }
    /* flatten onto the card color with the corners rounded onto the page bg: an opaque RGB565 image is a plain
     * copy per frame, where a full-card ARGB layer had to blend and the card had to clip its corners */
    static lv_image_dsc_t dsc;
    uint16_t *out = heap_caps_malloc(wd * h * 2, MALLOC_CAP_SPIRAM);
    if (!out) {
        heap_caps_free(pc.px);
        return;
    }
    const uint8_t *in = (const uint8_t *)pc.px; /* ARGB8888 bytes: B G R A */
    uint16_t dark = mix565(0, DARK, 255);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < wd; x++) {
            const uint8_t *q = in + (y * wd + x) * 4;
            uint16_t v = q[3] ? mix565(dark, (uint32_t)q[2] << 16 | q[1] << 8 | q[0], q[3]) : dark;
            float cov = corner_cover(x, y, wd, h, R);
            if (cov < 1) v = mix565(v, BG, (int)((1 - cov) * 255));
            out[y * wd + x] = v;
        }
    heap_caps_free(pc.px);
    dsc = (lv_image_dsc_t){.header = {.magic = LV_IMAGE_HEADER_MAGIC, .cf = LV_COLOR_FORMAT_RGB565,
                                      .w = wd, .h = h, .stride = wd * 2},
                           .data = (const uint8_t *)out, .data_size = wd * h * 2};
    lv_obj_t *img = lv_image_create(c);
    lv_image_set_src(img, &dsc);
    lv_obj_set_pos(img, 0, 0);
}

static lv_obj_t *wave_line(lv_obj_t *p, uint32_t color, lv_opa_t opa, int width) {
    lv_obj_t *l = lv_line_create(p);
    lv_obj_set_pos(l, 160, 18);
    lv_obj_set_style_line_color(l, lv_color_hex(color), 0);
    lv_obj_set_style_line_opa(l, opa, 0);
    lv_obj_set_style_line_width(l, width, 0);
    lv_obj_set_style_line_rounded(l, true, 0);
    return l;
}

#define WAVE_W 272
#define WAVE_H 84

/* smooth curve through the last WAVE_N readings (cubic segments, horizontal tangents) */
static int wave_points(const int *hist, lv_point_precise_t *pts, int wd) {
    int k = 0;
    for (int i = 0; i < WAVE_N; i++) {
        float x = (float)i * wd / (WAVE_N - 1), y = WAVE_H - 6 - hist[i] * (WAVE_H - 12) / 100.0f;
        if (!i) {
            pts[k++] = (lv_point_precise_t){x, y};
            continue;
        }
        float px = (float)(i - 1) * wd / (WAVE_N - 1), py = WAVE_H - 6 - hist[i - 1] * (WAVE_H - 12) / 100.0f;
        float mx = (px + x) / 2;
        for (int s = 1; s <= 8; s++) {
            float t = s / 8.0f, u = 1 - t;
            pts[k++] = (lv_point_precise_t){u * u * u * px + 3 * u * u * t * mx + 3 * u * t * t * mx + t * t * t * x,
                                            u * u * u * py + 3 * u * u * t * py + 3 * u * t * t * y + t * t * t * y};
        }
    }
    return k;
}

static void e2_create(lv_obj_t *t) {
    lv_obj_t *c = card(t, 12, 12, 214, 150, DARK);
    pattern_paint(c, 214, 150);
    w.e2_date = pill(c, 13, TEXT, OUTLINE, LV_OPA_COVER, 30, "--");
    lv_obj_set_pos(w.e2_date, 16, 14);
    w.e2_via = txt(c, false, 13, YEL, "");
    w.e2_time = txt_at(c, false, 54, TEXT, "--:--", 14, 80);
    lv_obj_set_style_text_letter_space(w.e2_time, -2, 0);

    c = card(t, 236, 12, 232, 150, YEL);
    txt_at(c, true, 15, INK, "Tocando agora", 16, 14);
    lv_obj_t *l = txt(c, false, 12, INK, "Spotify");
    lv_obj_set_style_opa(l, 160, 0);
    lv_obj_align(l, LV_ALIGN_TOP_RIGHT, -16, 17);
    w.e2_title = txt_line(c, true, 20, INK, 16, 44, 200);
    w.e2_artist = txt_line(c, false, 13, 0x4A4A3A, 16, 70, 200);
    round_btn(c, 16, 96, YEL, LV_OPA_COVER, YEL_EDGE, LV_OPA_COVER, INK, LV_SYMBOL_PREV, "prev");
    w.e2_play = play_btn(c, 64, 96, 104, 40, INK, YEL);
    round_btn(c, 176, 96, YEL, LV_OPA_COVER, YEL_EDGE, LV_OPA_COVER, INK, LV_SYMBOL_NEXT, "next");

    c = card(t, 12, 172, 456, 118, DARK);
    lv_obj_t *ic = box(c, 16, 12, 26, 26, DARK2, 8);
    for (int i = 0; i < 3; i++) {
        static const int hh[3] = {7, 12, 9};
        box(ic, 7 + i * 5, 20 - hh[i], 3, hh[i], YEL, 0);
    }
    txt_at(c, true, 15, TEXT, "Sistema", 50, 15);
    w.e2_cpu = txt_at(c, false, 36, TEXT, "--", 16, 40);
    txt_at(c, false, 12, MUTED, "Processador agora", 16, 80);
    w.e2_ram = txt_at(c, false, 12, MUTED, "", 16, 96);
    w.e2_wave_ram = wave_line(c, 0x6A6B70, LV_OPA_COVER, 2);
    w.e2_wave_cpu = wave_line(c, YEL, LV_OPA_COVER, 3);
    w.e2_dot = box(c, 0, 0, 12, 12, YEL, 6);
    lv_obj_set_style_border_color(w.e2_dot, lv_color_hex(DARK), 0);
    lv_obj_set_style_border_width(w.e2_dot, 3, 0);
    show(w.e2_dot, false);

    c = card(t, 12, 300, 456, 168, DARK);
    w.e2_nview = box(c, 0, 0, 456, 168, NONE, 0);
    txt_at(w.e2_nview, true, 15, TEXT, "Notificações", 16, 14);
    lv_obj_t *b = button(w.e2_nview, 0, 0, LV_SIZE_CONTENT, 28, DARK, LV_OPA_COVER, OUTLINE, LV_OPA_COVER, NULL);
    lv_obj_set_style_pad_hor(b, 14, 0);
    lv_obj_add_event_cb(b, w.on_clear, LV_EVENT_CLICKED, NULL);
    lv_obj_center(txt(b, false, 12, TEXT, "Limpar"));
    lv_obj_align(b, LV_ALIGN_TOP_RIGHT, -14, 10);
    for (int i = 0; i < 3; i++) nrow_create(&w.e2_rows[i], w.e2_nview, 16, 48 + i * 40, 424);
    w.e2_empty = txt(w.e2_nview, false, 14, MUTED, "Nenhuma notificação");
    lv_obj_align(w.e2_empty, LV_ALIGN_CENTER, 0, 14);
    w.e2_wview = box(c, 0, 0, 456, 168, NONE, 0);
    w.e2_head = txt_line(w.e2_wview, true, 15, TEXT, 16, 12, 340);
    w.e2_rain = txt(w.e2_wview, false, 12, MUTED, "");
    for (int i = 0; i < HOURS; i++) fcol_create(&w.e2_fc[i], w.e2_wview, 0, 158, 48, 26, true);
    show(w.e2_wview, false);
}

/* ---- E3 ---------------------------------------------------------------------------------------------------- */

static void e3_create(lv_obj_t *t) {
    lv_obj_t *c = w.e3_cover = card(t, 12, 12, 214, 276, DARK);
    cover_create(&w.e3c, c, 214, 276, 124);
    round_btn(c, 14, 14, 0x141416, 115, 0xFFFFFF, 90, TEXT, LV_SYMBOL_PREV, "prev");
    round_btn(c, 214 - 54, 14, 0x141416, 115, 0xFFFFFF, 90, TEXT, LV_SYMBOL_NEXT, "next");
    w.e3_title = txt_line(c, true, 18, TEXT, 12, 168, 190);
    lv_obj_set_style_text_align(w.e3_title, LV_TEXT_ALIGN_CENTER, 0);
    w.e3_artist = txt_line(c, false, 12, 0xD6D6D6, 12, 192, 190);
    lv_obj_set_style_text_align(w.e3_artist, LV_TEXT_ALIGN_CENTER, 0);
    w.e3_play = play_btn(c, (214 - 124) / 2, 220, 124, 42, YEL, INK);

    c = card(t, 12, 298, 214, 170, GRAY);
    txt_at(c, true, 15, INK, "Sistema", 14, 16);
    lv_obj_t *dot = box(c, 214 - 14 - 28, 12, 28, 28, INK, 14);
    w.e3_link_sym = lv_label_create(dot);
    lv_obj_set_style_text_font(w.e3_link_sym, &lv_font_montserrat_14, 0);
    lv_obj_set_style_text_color(w.e3_link_sym, lv_color_hex(TEXT), 0);
    lv_label_set_text(w.e3_link_sym, LV_SYMBOL_USB);
    lv_obj_center(w.e3_link_sym);
    static const char *names[3] = {"CPU", "RAM", "Disco"};
    for (int i = 0; i < 3; i++) {
        int x = 14 + i * 64;
        w.e3_arc[i] = ring(c, x, 72, 58, 6, INK, GRAY_TRACK);
        w.e3_pct[i] = txt(c, false, 15, INK, "--");
        lv_obj_align_to(w.e3_pct[i], w.e3_arc[i], LV_ALIGN_CENTER, 0, 0);
        lv_obj_t *n = txt(c, true, 12, INK, names[i]);
        lv_obj_align_to(n, w.e3_arc[i], LV_ALIGN_OUT_BOTTOM_MID, 0, 6);
    }

    c = card(t, 236, 12, 232, 196, YEL);
    txt_at(c, true, 15, INK, "Agora", 16, 16);
    w.e3_via = txt(c, false, 12, INK, "");
    lv_obj_set_style_opa(w.e3_via, 170, 0);
    w.e3_time = txt_at(c, false, 50, INK, "--:--", 14, 56);
    lv_obj_set_style_text_letter_space(w.e3_time, -2, 0);
    tiles_create(c, 16, 130, 52, 52, true, w.e3_tiles, w.e3_tday, w.e3_tnum);

    c = card(t, 236, 218, 232, 250, DARK);
    w.e3_nview = box(c, 0, 0, 232, 250, NONE, 0);
    txt_at(w.e3_nview, true, 15, TEXT, "Notificações", 16, 16);
    w.e3_count = count_badge(w.e3_nview);
    for (int i = 0; i < 4; i++) nrow_create(&w.e3_rows[i], w.e3_nview, 16, 54 + i * 46, 200);
    w.e3_empty = txt(w.e3_nview, false, 14, MUTED, "Nenhuma notificação");
    lv_obj_align(w.e3_empty, LV_ALIGN_CENTER, 0, 14);
    w.e3_wview = box(c, 0, 0, 232, 250, NONE, 0);
    txt_at(w.e3_wview, true, 15, TEXT, "Brasília", 16, 16);
    w.e3_rain = txt(w.e3_wview, false, 12, MUTED, "");
    w.e3_icon = icon_create(w.e3_wview, &w.e3_ic_big, 48);
    lv_obj_set_pos(w.e3_icon, 14, 44);
    w.e3_temp = txt_at(w.e3_wview, false, 34, TEXT, "", 72, 42);
    w.e3_cond = txt_line(w.e3_wview, false, 12, MUTED, 74, 80, 140);
    for (int i = 0; i < 5; i++) {
        int y = 110 + i * 27;
        w.e3_hl[i] = txt_at(w.e3_wview, false, 13, MUTED, "", 16, y);
        w.e3_hi[i] = icon_create(w.e3_wview, &w.e3_ic[i], 20);
        lv_obj_set_pos(w.e3_hi[i], 56, y - 1);
        w.e3_htrack[i] = box(w.e3_wview, 84, y + 6, 100, 8, DARK2, 4);
        w.e3_hfill[i] = box(w.e3_htrack[i], 0, 0, 50, 8, 0x55565D, 4);
        w.e3_hhatch[i] = lv_canvas_create(w.e3_htrack[i]);
        w.e3_hpx[i] = heap_caps_calloc(1, 100 * 8 * 4, MALLOC_CAP_SPIRAM);
        show(w.e3_hhatch[i], false);
        w.e3_ht[i] = txt(w.e3_wview, true, 13, TEXT, "");
        lv_obj_align(w.e3_ht[i], LV_ALIGN_TOP_RIGHT, -16, y);
        show(w.e3_hl[i], false), show(w.e3_hi[i], false), show(w.e3_htrack[i], false), show(w.e3_ht[i], false);
    }
    show(w.e3_wview, false);
}

static void e3_hours(void) {
    int temps[5], n = 0;
    const char *labels[5], *kinds[5];
    temps[n] = w.now_t, labels[n] = "agora", kinds[n++] = w.now_kind;
    for (int i = 0; i < 4 && w.h_ok[i]; i++) temps[n] = w.h_t[i], labels[n] = w.h_label[i], kinds[n++] = w.h_kind[i];
    int lo = temps[0], hi = temps[0];
    for (int i = 1; i < n; i++) lo = temps[i] < lo ? temps[i] : lo, hi = temps[i] > hi ? temps[i] : hi;
    lo -= 4;
    if (hi <= lo) hi = lo + 1;
    for (int i = 0; i < 5; i++) {
        bool on = i < n;
        show(w.e3_hl[i], on), show(w.e3_hi[i], on), show(w.e3_htrack[i], on), show(w.e3_ht[i], on);
        if (!on) continue;
        set(w.e3_hl[i], labels[i]);
        lv_obj_set_style_text_color(w.e3_hl[i], lv_color_hex(i ? MUTED : YEL), 0);
        icon_set(w.e3_hi[i], &w.e3_ic[i], kinds[i]);
        int fw = 100 * (temps[i] - lo) / (hi - lo);
        fw = fw < 16 ? 16 : fw > 100 ? 100 : fw;
        show(w.e3_hfill[i], i != 0);
        show(w.e3_hhatch[i], i == 0);
        if (i) lv_obj_set_width(w.e3_hfill[i], fw);
        else hatch_paint(w.e3_hhatch[i], w.e3_hpx[i], fw, 8, 4, DARK2);
        lv_label_set_text_fmt(w.e3_ht[i], "%d°", temps[i]);
        lv_obj_align(w.e3_ht[i], LV_ALIGN_TOP_RIGHT, -16, 110 + i * 27);
    }
}

/* ---- weather refresh --------------------------------------------------------------------------------------- */

/* "máx 28° · mín 21° · chuva 55%" -> rain part apart for the header's right side */
static void split_detail(char *rest, size_t rn, char *rain, size_t an) {
    snprintf(rest, rn, "%s", w.detail);
    rain[0] = 0;
    char *p = strstr(rest, "chuva");
    if (!p) return;
    snprintf(rain, an, "%s", p);
    while (p > rest && (p[-1] == ' ' || (unsigned char)p[-1] == 0xB7 || (unsigned char)p[-1] == 0xC2)) p--;
    *p = 0;
}

static void weather_refresh(void) {
    if (!w.has_weather) return;
    char rest[96], rain[32], line[256];
    split_detail(rest, sizeof(rest), rain, sizeof(rain));

    set(w.e1_city, w.city);
    set(w.e1_rain, rain);
    lv_obj_align(w.e1_rain, LV_ALIGN_TOP_RIGHT, -16, 17);
    snprintf(line, sizeof(line), "%s · %s", w.cond, rest);
    set(w.e1_detail, line);
    forecast_layout(w.e1_fc, 16, 191, 202, 32, 22, 70);

    snprintf(line, sizeof(line), "%s · %s · %s", w.city, w.cond, rest);
    set(w.e2_head, line);
    set(w.e2_rain, rain);
    lv_obj_align(w.e2_rain, LV_ALIGN_TOP_RIGHT, -16, 15);
    forecast_layout(w.e2_fc, 16, 424, 158, 48, 26, 46);

    set(w.e3_rain, rain);
    lv_obj_align(w.e3_rain, LV_ALIGN_TOP_RIGHT, -16, 19);
    lv_label_set_text_fmt(w.e3_temp, "%d°", w.now_t);
    set(w.e3_cond, w.cond);
    icon_set(w.e3_icon, &w.e3_ic_big, w.now_kind);
    e3_hours();
}

static void views_update(void);

/* W and the six H lines arrive together: one redraw for the lot, from the LVGL task, not per line in the
 * link task (a redraw is ~200 ms; seven in a row stalled the UART reader long enough to lose bytes) */
static void refresh_cb(lv_timer_t *t) {
    (void)t;
    weather_refresh();
    views_update();
}

static void refresh_soon(void) {
    static lv_timer_t *t;
    if (!t) {
        t = lv_timer_create(refresh_cb, 300, NULL);
        lv_timer_set_repeat_count(t, -1);
        lv_timer_pause(t);
    }
    lv_timer_set_repeat_count(t, 1);
    lv_timer_set_auto_delete(t, false);
    lv_timer_reset(t);
    lv_timer_resume(t);
}

static void views_update(void) {
    bool wx = w.notif_total == 0 && w.has_weather;
    show(w.e1_wview, wx), show(w.e1_nview, !wx);
    show(w.e2_wview, wx), show(w.e2_nview, !wx);
    show(w.e3_wview, wx), show(w.e3_nview, !wx);
}

/* ---- public ------------------------------------------------------------------------------------------------ */

void wise_init(lv_obj_t *const tiles[3], lv_event_cb_t on_clear) {
    w.on_clear = on_clear;
    for (int i = 0; i < 3; i++) {
        lv_obj_set_style_bg_color(tiles[i], lv_color_hex(BG), 0);
        lv_obj_set_style_bg_opa(tiles[i], LV_OPA_COVER, 0);
    }
    e1_create(tiles[0]);
    e2_create(tiles[1]);
    e3_create(tiles[2]);
    wise_music(false, false, "", "");
    wise_link("USB", true);
    wise_notifs(NULL, 0, 0);
}

void wise_stats(int cpu, int ram, int disk, bool stale) {
    char b[3][8];
    int v[3] = {cpu, ram, disk};
    for (int i = 0; i < 3; i++) {
        if (v[i] < 0) v[i] = 0;
        if (v[i] > 100) v[i] = 100;
        if (stale) snprintf(b[i], 8, "--");
        else snprintf(b[i], 8, "%d%%", v[i]);
    }
    set(w.e1_cpu, b[0]);
    lv_obj_align_to(w.e1_cpu, w.e1_ring, LV_ALIGN_CENTER, 0, 0);
    lv_arc_set_value(w.e1_ring, stale ? 0 : v[0]);
    set(w.e1_ram, b[1]);
    set(w.e1_disk, b[2]);
    lv_obj_align(w.e1_ram, LV_ALIGN_TOP_RIGHT, -16, 169);
    lv_obj_align(w.e1_disk, LV_ALIGN_TOP_RIGHT, -16, 195);

    set(w.e2_cpu, b[0]);
    char line[48];
    if (stale) snprintf(line, sizeof(line), "aguardando o notebook");
    else snprintf(line, sizeof(line), "%d%% RAM   %d%% disco", v[1], v[2]);
    set(w.e2_ram, line);
    if (!stale) {
        if (!w.hist_ok)
            for (int i = 0; i < WAVE_N; i++) w.hist_cpu[i] = v[0], w.hist_ram[i] = v[1];
        w.hist_ok = true;
        memmove(w.hist_cpu, w.hist_cpu + 1, sizeof(int) * (WAVE_N - 1));
        memmove(w.hist_ram, w.hist_ram + 1, sizeof(int) * (WAVE_N - 1));
        w.hist_cpu[WAVE_N - 1] = v[0], w.hist_ram[WAVE_N - 1] = v[1];
        int k = wave_points(w.hist_ram, w.wave_ram, WAVE_W - 6);
        lv_line_set_points(w.e2_wave_ram, w.wave_ram, k);
        k = wave_points(w.hist_cpu, w.wave_cpu, WAVE_W - 6);
        lv_line_set_points(w.e2_wave_cpu, w.wave_cpu, k);
        lv_point_precise_t end = w.wave_cpu[k - 1];
        lv_obj_set_pos(w.e2_dot, 160 + (int)end.x - 6, 18 + (int)end.y - 6);
    }
    show(w.e2_wave_cpu, !stale), show(w.e2_wave_ram, !stale), show(w.e2_dot, !stale);

    for (int i = 0; i < 3; i++) {
        lv_arc_set_value(w.e3_arc[i], stale ? 0 : v[i]);
        set(w.e3_pct[i], b[i]);
        lv_obj_align_to(w.e3_pct[i], w.e3_arc[i], LV_ALIGN_CENTER, 0, 0);
    }
}

void wise_link(const char *via, bool stale) {
    bool ble = via && strcmp(via, "USB");
    const char *sym = ble ? LV_SYMBOL_BLUETOOTH : LV_SYMBOL_USB;
    set(w.e1_link_sym, sym);
    lv_obj_center(w.e1_link_sym);
    set(w.e3_link_sym, sym);
    lv_obj_center(w.e3_link_sym);
    set(w.e1_link, stale ? "--" : ble ? "BLE" : "USB");
    set(w.e1_link2, stale ? "aguardando" : "conectado");
    set(w.e2_via, stale ? "/ aguardando" : ble ? "/ BLE" : "/ USB");
    lv_obj_align(w.e2_via, LV_ALIGN_TOP_RIGHT, -16, 20);
    set(w.e3_via, stale ? "aguardando" : ble ? "via Bluetooth" : "via USB");
    lv_obj_align(w.e3_via, LV_ALIGN_TOP_RIGHT, -16, 19);
}

void wise_clock(const char *time, const char *date, const char *days) {
    set(w.e1_time, time);
    set(w.e2_time, time);
    set(w.e3_time, time);
    set(w.e2_date, date);
    tiles_set(w.e1_tiles, w.e1_tday, w.e1_tnum, days);
    tiles_set(w.e3_tiles, w.e3_tday, w.e3_tnum, days);
}

void wise_music(bool on, bool playing, const char *title, const char *artist) {
    const char *t = on ? title : "Nada tocando", *a = on && artist[0] ? artist : "Spotify";
    set(w.e1_title, t);
    set(w.e1_artist, a);
    set(w.e2_title, t);
    set(w.e2_artist, a);
    set(w.e3_title, t);
    set(w.e3_artist, a);
    set(w.e1_play, playing ? LV_SYMBOL_PAUSE "  Pausar" : LV_SYMBOL_PLAY "  Tocar");
    set(w.e2_play, playing ? LV_SYMBOL_PAUSE : LV_SYMBOL_PLAY);
    set(w.e3_play, playing ? LV_SYMBOL_PAUSE "  Pausar" : LV_SYMBOL_PLAY "  Tocar");
    lv_obj_center(w.e1_play), lv_obj_center(w.e2_play), lv_obj_center(w.e3_play);
}

void wise_art(const lv_image_dsc_t *cover) {
    cover_set(&w.e1c, cover);
    cover_set(&w.e3c, cover);
}

void wise_notifs(const wise_notif_t *n, int shown, int total) {
    w.notif_total = total;
    for (int i = 0; i < 4; i++) {
        const wise_notif_t *p = i < shown ? &n[i] : NULL;
        if (i < 3) nrow_set(&w.e1_rows[i], p), nrow_set(&w.e2_rows[i], p);
        nrow_set(&w.e3_rows[i], p);
    }
    char c[16];
    snprintf(c, sizeof(c), "%d  ×", total);
    set(w.e1_count, c);
    set(w.e3_count, c);
    show(lv_obj_get_parent(w.e1_count), total > 0);
    show(lv_obj_get_parent(w.e3_count), total > 0);
    show(w.e1_empty, total == 0), show(w.e2_empty, total == 0), show(w.e3_empty, total == 0);
    views_update();
}

void wise_weather(const char *city, int temp, const char *kind, const char *cond, const char *detail) {
    if (w.has_weather && w.now_t == temp && !strcmp(w.now_kind, kind) && !strcmp(w.cond, cond) &&
        !strcmp(w.detail, detail))
        return; /* resent every 10 s, usually unchanged */
    snprintf(w.city, sizeof(w.city), "%s", city);
    /* the notebook sends the city upper-case for the dark page; title case reads better here */
    for (char *p = w.city + 1; *p; p++)
        if (*p >= 'A' && *p <= 'Z' && p[-1] != ' ') *p += 32;
        else if ((unsigned char)p[-1] == 0xC3 && (unsigned char)*p >= 0x80 && (unsigned char)*p <= 0x9E) *p += 32;
    w.now_t = temp;
    snprintf(w.now_kind, sizeof(w.now_kind), "%s", kind);
    snprintf(w.cond, sizeof(w.cond), "%s", cond);
    snprintf(w.detail, sizeof(w.detail), "%s", detail);
    w.has_weather = true;
    refresh_soon();
}

void wise_hour(int i, const char *hour, const char *kind, int temp) {
    if (i < 0 || i >= HOURS) return;
    if (w.h_ok[i] && w.h_t[i] == temp && !strcmp(w.h_label[i], hour) && !strcmp(w.h_kind[i], kind)) return;
    w.h_t[i] = temp;
    w.h_ok[i] = true;
    snprintf(w.h_label[i], sizeof(w.h_label[i]), "%s", hour);
    snprintf(w.h_kind[i], sizeof(w.h_kind[i]), "%s", kind);
    refresh_soon();
}
