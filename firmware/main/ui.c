/*
 * 480x480 screen, Skilljet style on a dark base: flat charcoal panels on near-black, one light panel (the clock),
 * lime accent, uppercase titles, square badges.
 *   top      SISTEMA (CPU, RAM, disk: value + the last 7 readings as pill columns) | AGORA (clock, date, link)
 *   music    album cover with the artist on a tag over its corner (like the name on the reference's photo),
 *            title, album and prev / play-pause / next beside it
 *   content  notifications as rows (newest first) or, when there are none, Brasília's weather over a plasma sky
 */
#include "ui.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"
#include "esp_heap_caps.h"
#include "link.h"
#include "plasma.h"
#include "wicon.h"

extern const uint8_t f_regular_start[] asm("_binary_archivo_400_ttf_start");
extern const uint8_t f_regular_end[] asm("_binary_archivo_400_ttf_end");
extern const uint8_t f_semibold_start[] asm("_binary_archivo_600_ttf_start");
extern const uint8_t f_semibold_end[] asm("_binary_archivo_600_ttf_end");

#define C_BG 0x0E1013
#define C_PANEL 0x1B1E24
#define C_LIGHT 0xC9CBD1
#define C_LINE 0x2A2E36
#define C_SLATE 0x3A4150
#define C_TEXT 0xECEEF1
#define C_MUTED 0x969CA6
#define C_INK 0x16181C
#define C_LIME 0xC8F27C
#define C_PILL 0xD9DCE2
#define C_WARN 0xFFB547
#define C_HOT 0xFF6B6B
#define C_ONLINE 0x3F7D1F
#define C_WAITING 0xA8661A
#define NO_BG 0xFFFFFFFF

#define PAD 8
#define COL_W 228
#define TOP_H 124
#define MUSIC_Y (PAD + TOP_H + PAD)
#define MUSIC_H UI_ART
#define SIDE_X (PAD + UI_ART + PAD)
#define SIDE_W (480 - PAD - SIDE_X)
#define CONTENT_Y_MUSIC (MUSIC_Y + MUSIC_H + PAD)
#define CONTENT_Y_NOMUSIC MUSIC_Y
#define CONTENT_W 464
#define HEAD_H 44
#define ROW_H 56
#define MAX_CARDS 30
#define STALE_MS 5000
#define PILLS 7
#define PILL_H 40
#define PILL_BOTTOM 102
#define HOURS 6
#define ICON_BIG 56
#define ART_BYTES (UI_ART * UI_ART * 2)
#define ART_RETRY_MS 15000

typedef struct {
    lv_obj_t *value, *pill[PILLS];
    int hist[PILLS];
} meter_t;

static struct {
    lv_font_t *f12b, *f13, *f13b, *f14, *f15b, *f16b, *f18b, *f20b, *f52b, *f72b;
    meter_t m[3];
    lv_obj_t *via_badge, *time, *date, *dot, *status;
    const char *via;
    uint32_t last_stats;
    bool stale;
    /* music */
    lv_obj_t *cover, *art, *art_icon, *tag, *tag_l, *side, *caption, *eq[3], *m_title, *m_album, *m_toggle_icon;
    uint8_t *art_px, *art_stage;
    char art_shown[24], art_want[24], art_stage_id[24];
    char s_title[128], s_album[96], s_artist[96];  /* last texts set (labels in DOT mode alter their own text) */
    size_t art_got;
    uint32_t art_req;
    bool playing, music_shown;
    /* notifications */
    lv_obj_t *notif, *count, *list, *empty, *newest_badge, *newest_chev;
    /* weather */
    lv_obj_t *wx, *wx_city, *wx_temp, *wx_cond, *wx_detail, *wx_icon;
    plasma_t *sky;
    int sky_h;
    pt_canvas_t icon_big;
    wkind_t kind;
    bool has_weather;
    int now_t, h_t[HOURS];
    bool h_ok[HOURS];
    char h_label[HOURS][8];
    lv_obj_t *grid_line[3], *curve, *dot_now, *t_val[HOURS + 1], *t_hour[HOURS + 1];
    lv_point_precise_t curve_pts[HOURS * 10 + 1], grid_pts[3][2];
    /* pairing */
    lv_obj_t *pin, *pin_digits;
    uint32_t last_frame, icon_acc;
    float t;
} ui;

/* ---- helpers ----------------------------------------------------------------------------------------------- */

static lv_font_t *ttf(bool bold, int px) {
    const uint8_t *s = bold ? f_semibold_start : f_regular_start, *e = bold ? f_semibold_end : f_regular_end;
    lv_font_t *f = lv_tiny_ttf_create_data_ex(s, e - s, px, LV_FONT_KERNING_NORMAL, 128);
    if (f) f->fallback = &lv_font_montserrat_14;
    return f;
}

static lv_obj_t *label(lv_obj_t *parent, const lv_font_t *f, uint32_t color, const char *txt) {
    lv_obj_t *l = lv_label_create(parent);
    lv_obj_set_style_text_font(l, f, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(color), 0);
    lv_label_set_text(l, txt);
    return l;
}

/* uppercase panel title, slightly tracked */
static lv_obj_t *title(lv_obj_t *parent, uint32_t color, const char *txt) {
    lv_obj_t *l = label(parent, ui.f13b, color, txt);
    lv_obj_set_style_text_letter_space(l, 1, 0);
    return l;
}

static lv_obj_t *badge(lv_obj_t *parent, uint32_t bg, uint32_t fg, const char *txt) {
    lv_obj_t *l = label(parent, ui.f12b, fg, txt);
    lv_obj_set_style_bg_color(l, lv_color_hex(bg), 0);
    lv_obj_set_style_bg_opa(l, LV_OPA_COVER, 0);
    lv_obj_set_style_pad_hor(l, 6, 0);
    lv_obj_set_style_pad_ver(l, 4, 0);
    return l;
}

static lv_obj_t *box(lv_obj_t *parent, int x, int y, int w, int h, uint32_t color, int radius) {
    lv_obj_t *o = lv_obj_create(parent);
    lv_obj_remove_style_all(o);
    lv_obj_set_pos(o, x, y);
    lv_obj_set_size(o, w, h);
    if (color != NO_BG) {
        lv_obj_set_style_bg_color(o, lv_color_hex(color), 0);
        lv_obj_set_style_bg_opa(o, LV_OPA_COVER, 0);
    }
    lv_obj_set_style_radius(o, radius, 0);
    lv_obj_remove_flag(o, LV_OBJ_FLAG_SCROLLABLE | LV_OBJ_FLAG_CLICKABLE);
    return o;
}

static bool set_text(lv_obj_t *l, const char *s) {
    if (!strcmp(lv_label_get_text(l), s)) return false;
    lv_label_set_text(l, s);
    return true;
}

static void show(lv_obj_t *o, bool on) {
    if (on) lv_obj_remove_flag(o, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_add_flag(o, LV_OBJ_FLAG_HIDDEN);
}

static int level(int v) { return v < 60 ? 0 : v < 85 ? 1 : 2; }
static uint32_t level_color(int v) {
    static const uint32_t c[3] = {C_LIME, C_WARN, C_HOT};
    return c[level(v)];
}

static void anim_simple(void *var, lv_anim_exec_xcb_t cb, int32_t from, int32_t to, uint32_t ms,
                        lv_anim_completed_cb_t done) {
    lv_anim_t a;
    lv_anim_init(&a);
    lv_anim_set_var(&a, var);
    lv_anim_set_exec_cb(&a, cb);
    lv_anim_set_values(&a, from, to);
    lv_anim_set_duration(&a, ms);
    lv_anim_set_path_cb(&a, lv_anim_path_ease_out);
    if (done) lv_anim_set_completed_cb(&a, done);
    lv_anim_start(&a);
}

static void anim_opa(void *o, int32_t v) { lv_obj_set_style_opa(o, (lv_opa_t)v, 0); }
static void anim_ty(void *o, int32_t v) { lv_obj_set_style_translate_y(o, v, 0); }
static void anim_tx(void *o, int32_t v) { lv_obj_set_style_translate_x(o, v, 0); }
static void anim_x(void *o, int32_t v) { lv_obj_set_x(o, v); }

/* ---- top: SISTEMA ------------------------------------------------------------------------------------------ */

static void anim_pill(void *o, int32_t h) {
    lv_obj_set_height(o, h);
    lv_obj_set_y(o, PILL_BOTTOM - h);
}

static void meter_create(meter_t *m, lv_obj_t *panel, int x, const char *name) {
    m->value = label(panel, ui.f18b, C_TEXT, "--");
    lv_obj_set_width(m->value, 72);
    lv_obj_set_style_text_align(m->value, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_set_pos(m->value, x, 42);
    int x0 = x + (72 - (PILLS * 5 + (PILLS - 1) * 3)) / 2;
    for (int i = 0; i < PILLS; i++) {
        m->pill[i] = box(panel, x0 + i * 8, 0, 5, 4, C_PILL, 3);
        anim_pill(m->pill[i], 4);
        lv_obj_set_style_bg_opa(m->pill[i], 50, 0);
        m->hist[i] = -1;
    }
    lv_obj_t *l = label(panel, ui.f12b, C_MUTED, name);
    lv_obj_set_style_text_letter_space(l, 1, 0);
    lv_obj_set_width(l, 72);
    lv_obj_set_style_text_align(l, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_set_pos(l, x, 106);
}

static void meter_set(meter_t *m, int v) {
    if (v < 0) v = 0;
    if (v > 100) v = 100;
    lv_label_set_text_fmt(m->value, "%d%%", v);
    memmove(m->hist, m->hist + 1, sizeof(int) * (PILLS - 1));
    m->hist[PILLS - 1] = v;
    for (int i = 0; i < PILLS; i++) {
        lv_obj_t *p = m->pill[i];
        int hv = m->hist[i];
        int h = hv < 0 ? 4 : (hv * PILL_H / 100 < 4 ? 4 : hv * PILL_H / 100);
        lv_obj_set_style_bg_color(p, lv_color_hex(i == PILLS - 1 ? level_color(v) : C_PILL), 0);
        lv_obj_set_style_bg_opa(p, hv < 0 ? 50 : LV_OPA_COVER, 0);
        lv_anim_delete(p, anim_pill);
        anim_simple(p, anim_pill, lv_obj_get_height(p), h, 300, NULL);
    }
}

static void meter_reset(meter_t *m) {
    lv_label_set_text(m->value, "--");
    for (int i = 0; i < PILLS; i++) {
        m->hist[i] = -1;
        lv_anim_delete(m->pill[i], anim_pill);
        anim_pill(m->pill[i], 4);
        lv_obj_set_style_bg_color(m->pill[i], lv_color_hex(C_PILL), 0);
        lv_obj_set_style_bg_opa(m->pill[i], 50, 0);
    }
}

/* ---- top: AGORA -------------------------------------------------------------------------------------------- */

static void status_set(bool stale) {
    lv_obj_set_style_bg_color(ui.dot, lv_color_hex(stale ? C_WAITING : C_ONLINE), 0);
    if (stale) lv_label_set_text(ui.status, "Aguardando notebook");
    else lv_label_set_text_fmt(ui.status, "Conectado por %s", ui.via ? ui.via : "USB");
    set_text(ui.via_badge, stale ? "--" : (ui.via && strcmp(ui.via, "USB") ? "BLE" : "USB"));
    lv_obj_align(ui.via_badge, LV_ALIGN_TOP_RIGHT, -12, 9);
}

/* ---- music: cover + side panel ----------------------------------------------------------------------------- */

static void anim_eq(void *o, int32_t v) {
    lv_obj_set_height(o, v);
    lv_obj_set_y(o, 25 - v);
}

static void eq_run(bool on) {
    for (int i = 0; i < 3; i++) {
        lv_anim_delete(ui.eq[i], anim_eq);
        show(ui.eq[i], on);
        if (!on) continue;
        lv_anim_t a;
        lv_anim_init(&a);
        lv_anim_set_var(&a, ui.eq[i]);
        lv_anim_set_exec_cb(&a, anim_eq);
        lv_anim_set_values(&a, 3, 11);
        lv_anim_set_duration(&a, 400 + i * 110);
        lv_anim_set_reverse_duration(&a, 400 + i * 110);
        lv_anim_set_delay(&a, i * 300);
        lv_anim_set_repeat_count(&a, LV_ANIM_REPEAT_INFINITE);
        lv_anim_set_path_cb(&a, lv_anim_path_ease_in_out);
        lv_anim_start(&a);
    }
}

static void on_media(lv_event_t *e) { link_send((const char *)lv_event_get_user_data(e)); }

static lv_obj_t *media_button(lv_obj_t *parent, const char *symbol, const char *cmd, int x, int y, int w, int h,
                              bool primary) {
    lv_obj_t *b = lv_button_create(parent);
    lv_obj_set_size(b, w, h);
    lv_obj_set_pos(b, x, y);
    lv_obj_set_style_bg_color(b, lv_color_hex(primary ? C_LIME : C_LINE), 0);
    lv_obj_set_style_bg_opa(b, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(b, lv_color_hex(primary ? C_TEXT : C_SLATE), LV_STATE_PRESSED);
    lv_obj_set_style_radius(b, 0, 0);
    lv_obj_set_style_shadow_width(b, 0, 0);
    lv_obj_add_event_cb(b, on_media, LV_EVENT_CLICKED, (void *)cmd);
    lv_obj_t *l = label(b, &lv_font_montserrat_24, primary ? C_INK : C_TEXT, symbol);
    lv_obj_center(l);
    return l;
}

static void art_placeholder(void) {
    ui.art_shown[0] = 0;
    show(ui.art, false);
    show(ui.art_icon, true);
}

/* the received cover goes on screen: fade in, and the artist tag slides in from the left */
void ui_art_commit(void) {
    memcpy(ui.art_px, ui.art_stage, ART_BYTES);
    snprintf(ui.art_shown, sizeof(ui.art_shown), "%s", ui.art_stage_id);
    show(ui.art_icon, false);
    show(ui.art, true);
    lv_obj_invalidate(ui.art);
    anim_simple(ui.art, anim_opa, 0, 255, 450, NULL);
    anim_simple(ui.tag, anim_tx, -UI_ART, 0, 450, NULL);
}

static void music_create(lv_obj_t *scr) {
    ui.cover = box(scr, PAD, MUSIC_Y, UI_ART, UI_ART, C_SLATE, 0);
    lv_obj_set_style_clip_corner(ui.cover, true, 0);
    ui.art_icon = label(ui.cover, &lv_font_montserrat_24, C_MUTED, LV_SYMBOL_AUDIO);
    lv_obj_center(ui.art_icon);
    ui.art_px = heap_caps_calloc(1, ART_BYTES, MALLOC_CAP_SPIRAM);
    ui.art_stage = heap_caps_calloc(1, ART_BYTES, MALLOC_CAP_SPIRAM);
    ui.art = lv_canvas_create(ui.cover);
    lv_canvas_set_buffer(ui.art, ui.art_px, UI_ART, UI_ART, LV_COLOR_FORMAT_RGB565);
    lv_obj_set_pos(ui.art, 0, 0);
    show(ui.art, false);
    /* the tag: a dark plate flush with the cover's bottom-left corner */
    ui.tag = box(ui.cover, 0, UI_ART - 30, LV_SIZE_CONTENT, 30, C_PANEL, 0);
    lv_obj_set_style_pad_hor(ui.tag, 10, 0);
    ui.tag_l = title(ui.tag, C_TEXT, "");
    lv_label_set_long_mode(ui.tag_l, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.tag_l, LV_ALIGN_LEFT_MID, 0, 0);

    ui.side = box(scr, SIDE_X, MUSIC_Y, SIDE_W, MUSIC_H, C_PANEL, 0);
    ui.caption = title(ui.side, C_MUTED, "TOCANDO AGORA");
    lv_obj_set_pos(ui.caption, 14, 14);
    lv_obj_update_layout(ui.caption);
    int ex = 14 + lv_obj_get_width(ui.caption) + 8;
    for (int i = 0; i < 3; i++) ui.eq[i] = box(ui.side, ex + i * 4, 0, 2, 11, C_LIME, 0);
    ui.m_title = label(ui.side, ui.f18b, C_TEXT, "");
    lv_obj_set_width(ui.m_title, SIDE_W - 28);
    lv_label_set_long_mode(ui.m_title, LV_LABEL_LONG_DOT);
    lv_obj_set_pos(ui.m_title, 14, 36);
    ui.m_album = label(ui.side, ui.f14, C_MUTED, "");
    lv_obj_set_size(ui.m_album, SIDE_W - 28, lv_font_get_line_height(ui.f14));  /* one line */
    lv_label_set_long_mode(ui.m_album, LV_LABEL_LONG_DOT);
    /* prev | play-pause (wide, primary) | next along the bottom */
    const int by = MUSIC_H - 14 - 50;
    media_button(ui.side, LV_SYMBOL_PREV, "prev", 14, by, 56, 50, false);
    ui.m_toggle_icon = media_button(ui.side, LV_SYMBOL_PLAY, "toggle", 14 + 56 + 8, by, SIDE_W - 28 - 2 * 64, 50, true);
    media_button(ui.side, LV_SYMBOL_NEXT, "next", SIDE_W - 14 - 56, by, 56, 50, false);
    eq_run(false);
    show(ui.cover, false);
    show(ui.side, false);
}

/* title on up to two lines, the album right under it */
static void music_text_layout(void) {
    lv_obj_t *t = ui.m_title;
    int lh = lv_font_get_line_height(ui.f18b), two = 2 * lh + 2;
    lv_obj_set_height(t, LV_SIZE_CONTENT);
    lv_label_set_long_mode(t, LV_LABEL_LONG_WRAP);
    lv_obj_update_layout(t);
    if (lv_obj_get_height(t) > two) {
        lv_label_set_long_mode(t, LV_LABEL_LONG_DOT);
        lv_obj_set_height(t, two);
    }
    lv_obj_update_layout(t);
    lv_obj_align_to(ui.m_album, t, LV_ALIGN_OUT_BOTTOM_LEFT, 0, 4);
}

/* ---- notifications ----------------------------------------------------------------------------------------- */

static void update_content(void);

static void on_clear(lv_event_t *e) {
    (void)e;
    lv_obj_clean(ui.list);
    ui.newest_badge = ui.newest_chev = NULL;
    update_content();
}

static void sweep_done(lv_anim_t *a) { lv_obj_delete_async(a->var); }

/* one pass of lime light across the newest row */
static void sweep(lv_obj_t *row) {
    lv_obj_t *band = lv_obj_create(row);
    lv_obj_remove_style_all(band);
    lv_obj_add_flag(band, LV_OBJ_FLAG_FLOATING | LV_OBJ_FLAG_IGNORE_LAYOUT);
    lv_obj_remove_flag(band, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_size(band, 140, ROW_H);
    lv_obj_set_pos(band, -160, 0);
    for (int i = 0; i < 2; i++) {
        lv_obj_t *h = box(band, i * 70, 0, 70, ROW_H, C_LIME, 0);
        lv_obj_set_style_bg_grad_color(h, lv_color_hex(C_LIME), 0);
        lv_obj_set_style_bg_grad_dir(h, LV_GRAD_DIR_HOR, 0);
        lv_obj_set_style_bg_main_opa(h, i ? 34 : 0, 0);
        lv_obj_set_style_bg_grad_opa(h, i ? 0 : 34, 0);
    }
    anim_simple(band, anim_x, -160, CONTENT_W, 900, sweep_done);
}

static uint32_t app_color(const char *app) {
    static const uint32_t pal[] = {0xE8A3F0, 0xFF9C8F, 0xF2B48A, 0x8FD3FF, 0xA8E6A1, 0xFFD479, 0xB4A7FF};
    uint32_t h = 5381;
    for (const char *p = app; *p; p++) h = h * 33 + (uint8_t)*p;
    return pal[h % (sizeof(pal) / sizeof(pal[0]))];
}

static void notif_create(lv_obj_t *scr) {
    ui.notif = box(scr, PAD, CONTENT_Y_MUSIC, CONTENT_W, 480 - PAD - CONTENT_Y_MUSIC, C_PANEL, 0);
    lv_obj_t *t = title(ui.notif, C_TEXT, "NOTIFICAÇÕES");
    lv_obj_align(t, LV_ALIGN_TOP_LEFT, 12, 15);
    ui.count = badge(ui.notif, C_SLATE, C_TEXT, "0");
    lv_obj_align_to(ui.count, t, LV_ALIGN_OUT_RIGHT_MID, 8, 0);
    lv_obj_t *b = lv_button_create(ui.notif);
    lv_obj_remove_style_all(b);
    lv_obj_set_size(b, 96, HEAD_H);
    lv_obj_align(b, LV_ALIGN_TOP_RIGHT, 0, 0);
    lv_obj_set_style_bg_color(b, lv_color_hex(C_LINE), LV_STATE_PRESSED);
    lv_obj_set_style_bg_opa(b, LV_OPA_COVER, LV_STATE_PRESSED);
    lv_obj_add_event_cb(b, on_clear, LV_EVENT_CLICKED, NULL);
    lv_obj_center(title(b, C_LIME, "LIMPAR"));
    box(ui.notif, 0, HEAD_H, CONTENT_W, 1, C_LINE, 0);

    ui.list = lv_obj_create(ui.notif);
    lv_obj_remove_style_all(ui.list);
    lv_obj_set_pos(ui.list, 0, HEAD_H + 1);
    lv_obj_set_width(ui.list, CONTENT_W);
    lv_obj_set_flex_flow(ui.list, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_scroll_dir(ui.list, LV_DIR_VER);
    lv_obj_set_scrollbar_mode(ui.list, LV_SCROLLBAR_MODE_OFF);
    lv_obj_add_flag(ui.list, LV_OBJ_FLAG_SCROLLABLE);

    ui.empty = label(ui.notif, ui.f14, C_MUTED, "Nenhuma notificação");
    lv_obj_align(ui.empty, LV_ALIGN_CENTER, 0, HEAD_H / 2);
}

/* ---- weather ----------------------------------------------------------------------------------------------- */

static void sky_build(int h) {
    if (ui.sky && ui.sky_h == h) return;
    plasma_destroy(ui.sky);
    ui.sky = plasma_create(ui.wx, CONTENT_W, h, 1, 0, C_PANEL, 0.42f, 0.42f, 1, PAL_CEU, 90);
    ui.sky->speed = 0.12f;
    ui.sky_h = h;
    lv_obj_move_to_index(ui.sky->canvas, 0);
}

static void weather_row_align(void) {
    lv_obj_update_layout(ui.wx_temp);
    lv_obj_align_to(ui.wx_cond, ui.wx_temp, LV_ALIGN_OUT_RIGHT_TOP, 12, 8);
    lv_obj_align_to(ui.wx_detail, ui.wx_temp, LV_ALIGN_OUT_RIGHT_TOP, 12, 32);
}

/* now + the next 6 hours: a smooth lime curve when there is room, otherwise just the hours and temperatures */
static void chart_update(void) {
    int h = lv_obj_get_height(ui.wx);
    bool curve = h >= 240;
    const float X0 = 34, X1 = 438, YT = h - 96, YB = h - 40;
    int temps[HOURS + 1], n = 1;
    temps[0] = ui.now_t;
    for (int i = 0; i < HOURS && ui.h_ok[i]; i++) temps[n++] = ui.h_t[i];
    int lo = temps[0], hi = temps[0];
    for (int i = 1; i < n; i++) lo = temps[i] < lo ? temps[i] : lo, hi = temps[i] > hi ? temps[i] : hi;
    lo -= 1, hi += 1;
    float px[HOURS + 1], py[HOURS + 1];
    for (int i = 0; i < n; i++) {
        px[i] = X0 + i * (X1 - X0) / (n > 1 ? n - 1 : 1);
        py[i] = curve ? YB - (float)(temps[i] - lo) / (hi - lo) * (YB - YT) : h - 40;
    }
    for (int g = 0; g < 3; g++) {
        float y = YT + g * (YB - YT) / 2;
        ui.grid_pts[g][0] = (lv_point_precise_t){X0, y};
        ui.grid_pts[g][1] = (lv_point_precise_t){X1, y};
        lv_line_set_points(ui.grid_line[g], ui.grid_pts[g], 2);
        show(ui.grid_line[g], curve);
    }
    /* cubic segments with horizontal tangents at each point */
    int k = 0;
    ui.curve_pts[k++] = (lv_point_precise_t){px[0], py[0]};
    for (int i = 0; i + 1 < n; i++) {
        float mx = (px[i] + px[i + 1]) / 2;
        for (int s = 1; s <= 10; s++) {
            float t = s / 10.0f, u = 1 - t;
            float x = u * u * u * px[i] + 3 * u * u * t * mx + 3 * u * t * t * mx + t * t * t * px[i + 1];
            float y = u * u * u * py[i] + 3 * u * u * t * py[i] + 3 * u * t * t * py[i + 1] + t * t * t * py[i + 1];
            ui.curve_pts[k++] = (lv_point_precise_t){x, y};
        }
    }
    lv_line_set_points(ui.curve, ui.curve_pts, k);
    show(ui.curve, curve);
    show(ui.dot_now, curve);
    lv_obj_set_pos(ui.dot_now, (int)px[0] - 6, (int)py[0] - 6);
    for (int i = 0; i <= HOURS; i++) {
        bool on = i < n;
        show(ui.t_val[i], on);
        show(ui.t_hour[i], on);
        if (!on) continue;
        lv_label_set_text_fmt(ui.t_val[i], "%d°", temps[i]);
        set_text(ui.t_hour[i], i == 0 ? "agora" : ui.h_label[i - 1]);
        lv_obj_update_layout(ui.t_val[i]);
        lv_obj_update_layout(ui.t_hour[i]);
        lv_obj_set_pos(ui.t_val[i], (int)px[i] - lv_obj_get_width(ui.t_val[i]) / 2, (int)py[i] - 24);
        lv_obj_set_pos(ui.t_hour[i], (int)px[i] - lv_obj_get_width(ui.t_hour[i]) / 2, h - 28);
    }
}

static lv_obj_t *chart_line(lv_obj_t *parent, uint32_t color, lv_opa_t opa, int width) {
    lv_obj_t *l = lv_line_create(parent);
    lv_obj_set_pos(l, 0, 0);
    lv_obj_set_style_line_color(l, lv_color_hex(color), 0);
    lv_obj_set_style_line_opa(l, opa, 0);
    lv_obj_set_style_line_width(l, width, 0);
    lv_obj_set_style_line_rounded(l, true, 0);
    return l;
}

static void weather_create(lv_obj_t *scr) {
    ui.wx = box(scr, PAD, CONTENT_Y_MUSIC, CONTENT_W, 480 - PAD - CONTENT_Y_MUSIC, C_PANEL, 0);
    ui.wx_city = title(ui.wx, C_TEXT, "");
    lv_obj_set_pos(ui.wx_city, 12, 15);
    lv_obj_t *b = badge(ui.wx, C_SLATE, C_TEXT, "SEM NOTIFICAÇÕES");
    lv_obj_align(b, LV_ALIGN_TOP_RIGHT, -12, 10);

    ui.icon_big.w = ui.icon_big.h = ICON_BIG;
    ui.icon_big.px = heap_caps_calloc(1, ICON_BIG * ICON_BIG * 4, MALLOC_CAP_SPIRAM);
    ui.wx_icon = lv_canvas_create(ui.wx);
    lv_canvas_set_buffer(ui.wx_icon, ui.icon_big.px, ICON_BIG, ICON_BIG, LV_COLOR_FORMAT_ARGB8888);
    lv_obj_set_pos(ui.wx_icon, 12, 44);
    ui.wx_temp = label(ui.wx, ui.f52b, C_TEXT, "");
    lv_obj_set_style_text_letter_space(ui.wx_temp, -1, 0);
    lv_obj_set_pos(ui.wx_temp, 80, 42);
    ui.wx_cond = label(ui.wx, ui.f16b, C_TEXT, "");
    ui.wx_detail = label(ui.wx, ui.f13, 0xC9CED6, "");

    for (int g = 0; g < 3; g++) ui.grid_line[g] = chart_line(ui.wx, C_TEXT, 30, 1);
    ui.curve = chart_line(ui.wx, C_LIME, LV_OPA_COVER, 3);
    ui.dot_now = box(ui.wx, 0, 0, 12, 12, C_TEXT, 6);
    lv_obj_set_style_border_color(ui.dot_now, lv_color_hex(C_LIME), 0);
    lv_obj_set_style_border_width(ui.dot_now, 2, 0);
    for (int i = 0; i <= HOURS; i++) {
        ui.t_val[i] = label(ui.wx, ui.f12b, C_TEXT, "");
        ui.t_hour[i] = label(ui.wx, ui.f12b, 0xC9CED6, "");
    }
    show(ui.wx, false);
}

/* ---- layout ------------------------------------------------------------------------------------------------ */

static void update_content(void) {
    int y = ui.music_shown ? CONTENT_Y_MUSIC : CONTENT_Y_NOMUSIC, h = 480 - PAD - y;
    uint32_t n = lv_obj_get_child_count(ui.list);
    bool weather = n == 0 && ui.has_weather;
    lv_obj_set_pos(ui.notif, PAD, y);
    lv_obj_set_height(ui.notif, h);
    lv_obj_set_height(ui.list, h - HEAD_H - 1);
    lv_label_set_text_fmt(ui.count, "%u", (unsigned)n);
    show(ui.empty, n == 0);
    if (weather) {
        lv_obj_set_pos(ui.wx, PAD, y);
        lv_obj_set_height(ui.wx, h);
        sky_build(h);
        chart_update();
    }
    show(ui.wx, weather);
    show(ui.notif, !weather);
    show(ui.cover, ui.music_shown);
    show(ui.side, ui.music_shown);
}

/* ---- frame timer: sky, weather icon, stale link ------------------------------------------------------------ */

static void frame(lv_timer_t *tm) {
    (void)tm;
    uint32_t dt = lv_tick_elaps(ui.last_frame);
    ui.last_frame = lv_tick_get();
    ui.t += dt / 1000.0f;
    if (!lv_obj_has_flag(ui.wx, LV_OBJ_FLAG_HIDDEN)) {
        plasma_step(ui.sky, dt);
        ui.icon_acc += dt;
        if (ui.icon_acc >= 50) {
            ui.icon_acc = 0;
            wicon_paint(&ui.icon_big, ui.kind, ui.t);
            lv_obj_invalidate(ui.wx_icon);
        }
    }
    bool stale = ui.last_stats == 0 || lv_tick_elaps(ui.last_stats) > STALE_MS;
    if (stale != ui.stale) {
        ui.stale = stale;
        status_set(stale);
        if (stale)
            for (int i = 0; i < 3; i++) meter_reset(&ui.m[i]);
    }
}

/* ---- public ------------------------------------------------------------------------------------------------ */

void ui_init(void) {
    ui.f12b = ttf(true, 12), ui.f13 = ttf(false, 13), ui.f13b = ttf(true, 13), ui.f14 = ttf(false, 14);
    ui.f15b = ttf(true, 15), ui.f16b = ttf(true, 16), ui.f18b = ttf(true, 18), ui.f20b = ttf(true, 20);
    ui.f52b = ttf(true, 52), ui.f72b = ttf(true, 72);

    lv_obj_t *scr = lv_screen_active();
    lv_obj_set_style_bg_color(scr, lv_color_hex(C_BG), 0);
    lv_obj_remove_flag(scr, LV_OBJ_FLAG_SCROLLABLE);

    /* SISTEMA */
    lv_obj_t *sys = box(scr, PAD, PAD, COL_W, TOP_H, C_PANEL, 0);
    lv_obj_set_pos(title(sys, C_TEXT, "SISTEMA"), 12, 12);
    ui.via_badge = badge(sys, C_SLATE, C_TEXT, "--");
    box(sys, 0, 36, COL_W, 1, C_LINE, 0);
    static const char *names[3] = {"CPU", "RAM", "DISCO"};
    for (int i = 0; i < 3; i++) meter_create(&ui.m[i], sys, 6 + i * 72, names[i]);

    /* AGORA (the light panel) */
    lv_obj_t *clk = box(scr, PAD + COL_W + PAD, PAD, COL_W, TOP_H, C_LIGHT, 0);
    lv_obj_set_pos(title(clk, C_INK, "AGORA"), 12, 12);
    ui.date = badge(clk, C_INK, C_LIGHT, "--");
    lv_obj_align(ui.date, LV_ALIGN_TOP_RIGHT, -12, 9);
    ui.time = label(clk, ui.f52b, C_INK, "--:--");
    lv_obj_set_style_text_letter_space(ui.time, -1, 0);
    lv_obj_set_pos(ui.time, 11, 38);
    ui.dot = box(clk, 12, 104, 8, 8, C_WAITING, 0);
    ui.status = label(clk, ui.f13, C_INK, "");
    lv_obj_set_pos(ui.status, 26, 100);
    ui.stale = true;
    status_set(true);

    music_create(scr);
    notif_create(scr);
    weather_create(scr);
    update_content();

    ui.last_frame = lv_tick_get();
    lv_timer_create(frame, 33, NULL);
}

void ui_set_stats(int cpu, int ram, int disk, const char *via) {
    ui.last_stats = lv_tick_get();
    if (ui.last_stats == 0) ui.last_stats = 1;
    meter_set(&ui.m[0], cpu);
    meter_set(&ui.m[1], ram);
    meter_set(&ui.m[2], disk);
    if (ui.stale || ui.via != via) {
        ui.via = via;
        ui.stale = false;
        status_set(false);
    }
}

void ui_set_clock(const char *time, const char *date) {
    set_text(ui.time, time);
    if (set_text(ui.date, date)) lv_obj_align(ui.date, LV_ALIGN_TOP_RIGHT, -12, 9);
}

void ui_set_music(const char *state, const char *title_, const char *artist, const char *album, const char *art) {
    bool on = strcmp(state, "stopped") != 0 && (title_[0] || artist[0]);
    bool playing = on && strcmp(state, "playing") == 0;
    if (on != ui.music_shown) {
        ui.music_shown = on;
        update_content();
    }
    if (!on) return;
    if (!artist[0]) artist = "SPOTIFY";
    if (strcmp(ui.s_title, title_) || strcmp(ui.s_album, album)) {
        snprintf(ui.s_title, sizeof(ui.s_title), "%s", title_);
        snprintf(ui.s_album, sizeof(ui.s_album), "%s", album);
        lv_label_set_text(ui.m_title, title_);
        lv_label_set_text(ui.m_album, album);
        music_text_layout();
    }
    if (strcmp(ui.s_artist, artist)) {
        snprintf(ui.s_artist, sizeof(ui.s_artist), "%s", artist);
        lv_label_set_text(ui.tag_l, artist);
        /* one line: as wide as the name, at most the cover minus the tag's padding, "..." past that */
        lv_point_t sz;
        lv_text_get_size(&sz, lv_label_get_text(ui.tag_l), ui.f13b, 1, 0, LV_COORD_MAX, LV_TEXT_FLAG_NONE);
        lv_obj_set_size(ui.tag_l, sz.x + 6 < UI_ART - 20 ? sz.x + 6 : UI_ART - 20, lv_font_get_line_height(ui.f13b));
    }
    if (playing != ui.playing) {
        ui.playing = playing;
        lv_label_set_text(ui.m_toggle_icon, playing ? LV_SYMBOL_PAUSE : LV_SYMBOL_PLAY);
        set_text(ui.caption, playing ? "TOCANDO AGORA" : "PAUSADO");
        eq_run(playing);
    }
    /* cover: ask the notebook for it when it is not the one on screen (new track, or this board rebooted) */
    if (!art[0]) {
        if (ui.art_shown[0]) art_placeholder();
        ui.art_want[0] = 0;
    } else if (strcmp(art, ui.art_shown)) {
        bool fresh = strcmp(art, ui.art_want) != 0;
        if (fresh) art_placeholder();
        if (fresh || lv_tick_elaps(ui.art_req) > ART_RETRY_MS) {
            snprintf(ui.art_want, sizeof(ui.art_want), "%s", art);
            ui.art_req = lv_tick_get();
            link_request_art(art, 0);
        }
    }
}

static int b64_val(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

int ui_art_chunk(const char *id, int offset, const char *b64, size_t *resume) {
    if (strcmp(id, ui.art_want) || !strcmp(id, ui.art_shown)) return 0;  /* not the cover on its way to the screen */
    if (strcmp(id, ui.art_stage_id) || offset == 0) {
        snprintf(ui.art_stage_id, sizeof(ui.art_stage_id), "%s", id);
        ui.art_got = 0;
    }
    if (offset < (int)ui.art_got) return 0;  /* already have it (a resend overlapping) */
    if (offset > (int)ui.art_got) {           /* a piece went missing */
        *resume = ui.art_got;
        return -1;
    }
    uint32_t acc = 0;
    int bits = 0;
    size_t pos = offset;
    for (const char *p = b64; *p && pos < ART_BYTES; p++) {
        int v = b64_val(*p);
        if (v < 0) continue;
        acc = (acc << 6) | v, bits += 6;
        if (bits >= 8) {
            bits -= 8;
            ui.art_stage[pos++] = (uint8_t)(acc >> bits);
        }
    }
    ui.art_got = pos;
    return ui.art_got >= ART_BYTES ? 1 : 0;
}

lv_draw_buf_t *ui_snapshot(void) {
    /* one buffer for the board's lifetime: a 460 KB allocation per request fails once PSRAM fragments */
    static lv_draw_buf_t buf;
    static uint8_t *mem;
    const uint32_t stride = BOARD_LCD_W * 2, size = stride * BOARD_LCD_H;
    if (!mem) {
        mem = heap_caps_aligned_alloc(64, size, MALLOC_CAP_SPIRAM);
        if (!mem || lv_draw_buf_init(&buf, BOARD_LCD_W, BOARD_LCD_H, LV_COLOR_FORMAT_RGB565, stride, mem, size) != LV_RESULT_OK) {
            heap_caps_free(mem);
            mem = NULL;
            return NULL;
        }
    }
    bool pin = ui.pin && !lv_obj_has_flag(ui.pin, LV_OBJ_FLAG_HIDDEN);
    lv_obj_t *obj = pin ? lv_layer_top() : lv_screen_active();
    return lv_snapshot_take_to_draw_buf(obj, LV_COLOR_FORMAT_RGB565, &buf) == LV_RESULT_OK ? &buf : NULL;
}

void ui_set_weather(const char *city, const char *temp, const char *kind, const char *cond, const char *detail) {
    wkind_t k = wicon_kind(kind);
    set_text(ui.wx_city, city);
    set_text(ui.wx_temp, temp);
    set_text(ui.wx_cond, cond);
    set_text(ui.wx_detail, detail);
    weather_row_align();
    ui.now_t = atoi(temp);
    if (!ui.has_weather || k != ui.kind) {
        ui.kind = k;
        wicon_paint(&ui.icon_big, k, ui.t);
        lv_obj_invalidate(ui.wx_icon);
    }
    if (!ui.has_weather) {
        ui.has_weather = true;
        update_content();
    } else if (!lv_obj_has_flag(ui.wx, LV_OBJ_FLAG_HIDDEN)) {
        chart_update();
    }
}

void ui_set_hour(int i, const char *hour, const char *kind, const char *temp) {
    (void)kind;
    if (i < 0 || i >= HOURS) return;
    int v = atoi(temp);
    if (ui.h_ok[i] && ui.h_t[i] == v && !strcmp(ui.h_label[i], hour)) return;
    ui.h_t[i] = v;
    ui.h_ok[i] = true;
    snprintf(ui.h_label[i], sizeof(ui.h_label[i]), "%s", hour);
    if (ui.has_weather && !lv_obj_has_flag(ui.wx, LV_OBJ_FLAG_HIDDEN)) chart_update();
}

void ui_add_notification(const char *time, const char *app, const char *ttl, const char *body) {
    if (lv_obj_get_child_count(ui.list) >= MAX_CARDS) lv_obj_delete(lv_obj_get_child(ui.list, -1));
    if (ui.newest_badge) {
        show(ui.newest_badge, false);
        show(ui.newest_chev, true);
    }
    if (!app[0]) app = "Sistema";
    if (!ttl[0]) ttl = app;
    uint32_t color = app_color(app);
    const int inner = CONTENT_W - 24, text_x = 48, text_r = inner - 52;

    lv_obj_t *row = lv_obj_create(ui.list);
    lv_obj_remove_style_all(row);
    lv_obj_set_size(row, CONTENT_W, ROW_H);
    lv_obj_set_style_pad_hor(row, 12, 0);
    lv_obj_set_style_border_color(row, lv_color_hex(C_LINE), 0);
    lv_obj_set_style_border_width(row, 1, 0);
    lv_obj_set_style_border_side(row, LV_BORDER_SIDE_BOTTOM, 0);
    lv_obj_remove_flag(row, LV_OBJ_FLAG_SCROLLABLE | LV_OBJ_FLAG_CLICKABLE);

    lv_obj_t *av = box(row, 0, 10, 36, 36, color, 18);
    char ini[5] = {0};
    unsigned char c0 = (unsigned char)app[0];
    int len = c0 >= 0xF0 ? 4 : c0 >= 0xE0 ? 3 : c0 >= 0xC0 ? 2 : 1;
    memcpy(ini, app, len);
    if (len == 1 && ini[0] >= 'a' && ini[0] <= 'z') ini[0] -= 32;
    lv_obj_center(label(av, ui.f15b, C_INK, ini));

    lv_obj_t *meta = label(row, ui.f12b, C_MUTED, "");
    lv_label_set_text_fmt(meta, "%.24s · %s", app, time);
    lv_obj_update_layout(meta);
    int mw = lv_obj_get_width(meta);
    if (mw > 150) {
        lv_obj_set_width(meta, 150);
        lv_label_set_long_mode(meta, LV_LABEL_LONG_DOT);
        mw = 150;
    }
    lv_obj_set_pos(meta, text_r - mw, 11);
    lv_obj_t *ti = label(row, ui.f15b, C_TEXT, ttl);
    lv_label_set_long_mode(ti, LV_LABEL_LONG_DOT);
    lv_obj_set_width(ti, text_r - text_x - mw - 8);
    lv_obj_set_pos(ti, text_x, 8);
    lv_obj_t *b = label(row, ui.f14, C_MUTED, body[0] ? body : " ");
    lv_label_set_long_mode(b, LV_LABEL_LONG_DOT);
    lv_obj_set_size(b, text_r - text_x, lv_font_get_line_height(ui.f14));
    lv_obj_set_pos(b, text_x, 30);

    ui.newest_badge = badge(row, C_LIME, C_INK, "NOVA");
    lv_obj_align(ui.newest_badge, LV_ALIGN_RIGHT_MID, 0, 0);
    ui.newest_chev = label(row, &lv_font_montserrat_14, C_MUTED, LV_SYMBOL_RIGHT);
    lv_obj_align(ui.newest_chev, LV_ALIGN_RIGHT_MID, -4, 0);
    show(ui.newest_chev, false);

    lv_obj_move_to_index(row, 0);
    lv_obj_scroll_to_y(ui.list, 0, LV_ANIM_OFF);
    update_content();
    anim_simple(row, anim_opa, 0, 255, 250, NULL);
    anim_simple(row, anim_ty, -12, 0, 250, NULL);
    sweep(row);
}

void ui_show_pin(uint32_t pin) {
    if (!pin && !ui.pin) return;
    if (!ui.pin) {
        ui.pin = lv_obj_create(lv_layer_top());
        lv_obj_remove_style_all(ui.pin);
        lv_obj_set_size(ui.pin, BOARD_LCD_W, BOARD_LCD_H);
        lv_obj_set_style_bg_color(ui.pin, lv_color_hex(C_PANEL), 0);
        lv_obj_set_style_bg_opa(ui.pin, LV_OPA_COVER, 0);
        lv_obj_t *t = title(ui.pin, C_MUTED, "PAREAR COM O NOTEBOOK");
        lv_obj_align(t, LV_ALIGN_CENTER, 0, -100);
        ui.pin_digits = label(ui.pin, ui.f72b, C_LIME, "");
        lv_obj_t *h = label(ui.pin, ui.f20b, C_TEXT, "Digite este PIN no notebook");
        lv_obj_align(h, LV_ALIGN_CENTER, 0, 80);
    }
    if (!pin) {
        show(ui.pin, false);
        return;
    }
    lv_label_set_text_fmt(ui.pin_digits, "%03u %03u", (unsigned)(pin / 1000), (unsigned)(pin % 1000));
    lv_obj_align(ui.pin_digits, LV_ALIGN_CENTER, 0, -10);
    show(ui.pin, true);
}
