/*
 * 480x480 screen: three gauges (CPU, RAM, disk) on top, the notebook's notifications below, newest first.
 */
#include "ui.h"

#include <string.h>

#include "board.h"
#include "link.h"
#include "lvgl.h"

extern const uint8_t f_regular_start[] asm("_binary_outfit_regular_ttf_start");
extern const uint8_t f_regular_end[] asm("_binary_outfit_regular_ttf_end");
extern const uint8_t f_semibold_start[] asm("_binary_outfit_semibold_ttf_start");
extern const uint8_t f_semibold_end[] asm("_binary_outfit_semibold_ttf_end");

#define C_BG 0x0E1014
#define C_CARD 0x1A1E25
#define C_TRACK 0x262B33
#define C_TEXT 0xEDEFF2
#define C_MUTED 0x8A919C
#define C_ACCENT 0x5AA9FF
#define C_OK 0x3DDC84
#define C_WARN 0xFFB547
#define C_HOT 0xFF5A5F

#define MAX_CARDS 30
#define GAUGE 140
#define STALE_MS 5000

typedef struct {
    lv_obj_t *arc, *value;
} gauge_t;

/* y of the notifications header without / with the music strip */
#define HEAD_Y 188
#define MUSIC_Y 184
#define MUSIC_H 84
#define HEAD_Y_MUSIC (MUSIC_Y + MUSIC_H + 10)

static struct {
    lv_font_t *f16, *f16b, *f20b, *f28b, *f72b;
    gauge_t g[3];
    lv_obj_t *list, *empty, *count, *status, *title, *clear;
    lv_obj_t *newest;
    lv_obj_t *music, *m_title, *m_artist, *m_toggle;
    lv_obj_t *pin, *pin_digits;
    const char *via;
    bool music_shown;
    uint32_t last_stats;
} ui;

static lv_font_t *ttf(const uint8_t *s, const uint8_t *e, int px) {
    lv_font_t *f = lv_tiny_ttf_create_data_ex(s, e - s, px, LV_FONT_KERNING_NORMAL, 256);
    if (f) f->fallback = &lv_font_montserrat_14;
    return f;
}

static lv_obj_t *label(lv_obj_t *parent, lv_font_t *f, uint32_t color, const char *txt) {
    lv_obj_t *l = lv_label_create(parent);
    lv_obj_set_style_text_font(l, f, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(color), 0);
    lv_label_set_text(l, txt);
    return l;
}

static uint32_t level_color(int pct) { return pct < 60 ? C_OK : pct < 85 ? C_WARN : C_HOT; }

static void gauge_create(gauge_t *g, lv_obj_t *scr, int x, const char *name) {
    g->arc = lv_arc_create(scr);
    lv_obj_set_size(g->arc, GAUGE, GAUGE);
    lv_obj_set_pos(g->arc, x, 14);
    lv_arc_set_bg_angles(g->arc, 135, 45);
    lv_arc_set_range(g->arc, 0, 100);
    lv_arc_set_value(g->arc, 0);
    lv_obj_remove_style(g->arc, NULL, LV_PART_KNOB);
    lv_obj_remove_flag(g->arc, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_style_arc_width(g->arc, 12, LV_PART_MAIN);
    lv_obj_set_style_arc_width(g->arc, 12, LV_PART_INDICATOR);
    lv_obj_set_style_arc_color(g->arc, lv_color_hex(C_TRACK), LV_PART_MAIN);
    lv_obj_set_style_arc_color(g->arc, lv_color_hex(C_OK), LV_PART_INDICATOR);

    g->value = label(g->arc, ui.f28b, C_TEXT, "--");
    lv_obj_align(g->value, LV_ALIGN_CENTER, 0, -6);
    lv_obj_t *n = label(g->arc, ui.f16, C_MUTED, name);
    lv_obj_align(n, LV_ALIGN_BOTTOM_MID, 0, -6);
}

static void gauge_set(gauge_t *g, int pct) {
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;
    lv_arc_set_value(g->arc, pct);
    lv_obj_set_style_arc_color(g->arc, lv_color_hex(level_color(pct)), LV_PART_INDICATOR);
    lv_label_set_text_fmt(g->value, "%d%%", pct);
}

/* gauges go grey and show "--" when the notebook stops sending */
static void stale_check(lv_timer_t *t) {
    (void)t;
    bool stale = ui.last_stats == 0 || lv_tick_elaps(ui.last_stats) > STALE_MS;
    if (stale) lv_label_set_text(ui.status, "aguardando notebook");
    else lv_label_set_text_fmt(ui.status, "conectado · %s", ui.via);
    lv_obj_set_style_text_color(ui.status, lv_color_hex(stale ? C_WARN : C_OK), 0);
    if (!stale) return;
    for (int i = 0; i < 3; i++) {
        lv_arc_set_value(ui.g[i].arc, 0);
        lv_label_set_text(ui.g[i].value, "--");
    }
}

static void update_count(void) {
    uint32_t n = lv_obj_get_child_count(ui.list);
    if (n == 0) lv_label_set_text(ui.count, "");
    else lv_label_set_text_fmt(ui.count, "%u", (unsigned)n);
    if (n == 0) lv_obj_remove_flag(ui.empty, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_add_flag(ui.empty, LV_OBJ_FLAG_HIDDEN);
}

/* moves the notifications block below the music strip, or back up when nothing plays */
static void layout(bool music) {
    int y = music ? HEAD_Y_MUSIC : HEAD_Y;
    lv_obj_set_y(ui.title, y);
    lv_obj_align_to(ui.count, ui.title, LV_ALIGN_OUT_RIGHT_MID, 10, 1);
    lv_obj_set_y(ui.clear, y - 4);
    lv_obj_set_y(ui.list, y + 38);
    lv_obj_set_height(ui.list, BOARD_LCD_H - (y + 38));
    lv_obj_set_y(ui.empty, y + 142);
    if (music) lv_obj_remove_flag(ui.music, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_add_flag(ui.music, LV_OBJ_FLAG_HIDDEN);
    ui.music_shown = music;
}

static void on_media(lv_event_t *e) { link_send((const char *)lv_event_get_user_data(e)); }

static lv_obj_t *media_button(lv_obj_t *parent, const char *symbol, const char *cmd, int x) {
    lv_obj_t *b = lv_button_create(parent);
    lv_obj_set_size(b, 52, 52);
    lv_obj_align(b, LV_ALIGN_RIGHT_MID, x, 0);
    lv_obj_set_style_bg_color(b, lv_color_hex(C_TRACK), 0);
    lv_obj_set_style_bg_color(b, lv_color_hex(C_ACCENT), LV_STATE_PRESSED);
    lv_obj_set_style_radius(b, 26, 0);
    lv_obj_set_style_shadow_width(b, 0, 0);
    lv_obj_add_event_cb(b, on_media, LV_EVENT_CLICKED, (void *)cmd);
    lv_obj_t *l = lv_label_create(b);
    lv_obj_set_style_text_font(l, &lv_font_montserrat_24, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(C_TEXT), 0);
    lv_label_set_text(l, symbol);
    lv_obj_center(l);
    return l;
}

static void music_create(lv_obj_t *scr) {
    ui.music = lv_obj_create(scr);
    lv_obj_set_pos(ui.music, 12, MUSIC_Y);
    lv_obj_set_size(ui.music, BOARD_LCD_W - 24, MUSIC_H);
    lv_obj_set_style_bg_color(ui.music, lv_color_hex(C_CARD), 0);
    lv_obj_set_style_border_width(ui.music, 0, 0);
    lv_obj_set_style_radius(ui.music, 14, 0);
    lv_obj_set_style_pad_hor(ui.music, 14, 0);
    lv_obj_set_style_pad_ver(ui.music, 0, 0);
    lv_obj_remove_flag(ui.music, LV_OBJ_FLAG_SCROLLABLE);

    const int text_w = BOARD_LCD_W - 24 - 28 - 3 * 58;
    ui.m_title = label(ui.music, ui.f20b, C_TEXT, "");
    lv_obj_set_width(ui.m_title, text_w);
    lv_label_set_long_mode(ui.m_title, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.m_title, LV_ALIGN_LEFT_MID, 0, -12);
    ui.m_artist = label(ui.music, ui.f16, C_MUTED, "");
    lv_obj_set_width(ui.m_artist, text_w);
    lv_label_set_long_mode(ui.m_artist, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.m_artist, LV_ALIGN_LEFT_MID, 0, 14);

    media_button(ui.music, LV_SYMBOL_NEXT, "next", 0);
    ui.m_toggle = media_button(ui.music, LV_SYMBOL_PLAY, "toggle", -58);
    media_button(ui.music, LV_SYMBOL_PREV, "prev", -116);
}

static void on_clear(lv_event_t *e) {
    (void)e;
    lv_obj_clean(ui.list);
    ui.newest = NULL;
    update_count();
}

void ui_init(void) {
    ui.f16 = ttf(f_regular_start, f_regular_end, 16);
    ui.f16b = ttf(f_semibold_start, f_semibold_end, 16);
    ui.f20b = ttf(f_semibold_start, f_semibold_end, 20);
    ui.f28b = ttf(f_semibold_start, f_semibold_end, 28);
    ui.f72b = ttf(f_semibold_start, f_semibold_end, 72);

    lv_obj_t *scr = lv_screen_active();
    lv_obj_set_style_bg_color(scr, lv_color_hex(C_BG), 0);
    lv_obj_remove_flag(scr, LV_OBJ_FLAG_SCROLLABLE);

    gauge_create(&ui.g[0], scr, 15, "CPU");
    gauge_create(&ui.g[1], scr, 170, "RAM");
    gauge_create(&ui.g[2], scr, 325, "DISCO");

    ui.status = label(scr, ui.f16, C_WARN, "aguardando notebook");
    lv_obj_align(ui.status, LV_ALIGN_TOP_MID, 0, 156);

    ui.title = label(scr, ui.f20b, C_TEXT, "Notificações");
    lv_obj_set_pos(ui.title, 16, HEAD_Y);
    ui.count = label(scr, ui.f16b, C_ACCENT, "");

    lv_obj_t *btn = ui.clear = lv_button_create(scr);
    lv_obj_set_size(btn, 96, 34);
    lv_obj_set_pos(btn, BOARD_LCD_W - 96 - 14, HEAD_Y - 4);
    lv_obj_set_style_bg_color(btn, lv_color_hex(C_TRACK), 0);
    lv_obj_set_style_radius(btn, 17, 0);
    lv_obj_set_style_shadow_width(btn, 0, 0);
    lv_obj_add_event_cb(btn, on_clear, LV_EVENT_CLICKED, NULL);
    lv_obj_t *bl = label(btn, ui.f16b, C_TEXT, "Limpar");
    lv_obj_center(bl);

    ui.list = lv_obj_create(scr);
    lv_obj_set_x(ui.list, 0);
    lv_obj_set_width(ui.list, BOARD_LCD_W);
    lv_obj_set_style_bg_opa(ui.list, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(ui.list, 0, 0);
    lv_obj_set_style_radius(ui.list, 0, 0);
    lv_obj_set_style_pad_hor(ui.list, 12, 0);
    lv_obj_set_style_pad_ver(ui.list, 4, 0);
    lv_obj_set_style_pad_row(ui.list, 8, 0);
    lv_obj_set_flex_flow(ui.list, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_scroll_dir(ui.list, LV_DIR_VER);
    lv_obj_set_scrollbar_mode(ui.list, LV_SCROLLBAR_MODE_OFF);

    ui.empty = label(scr, ui.f16, C_MUTED, "Nenhuma notificação");
    lv_obj_align(ui.empty, LV_ALIGN_TOP_MID, 0, 0);

    music_create(scr);
    layout(false);

    lv_timer_create(stale_check, 1000, NULL);
    stale_check(NULL);
    update_count();
}

void ui_set_stats(int cpu, int ram, int disk, const char *via) {
    ui.via = via;
    ui.last_stats = lv_tick_get();
    if (ui.last_stats == 0) ui.last_stats = 1;
    gauge_set(&ui.g[0], cpu);
    gauge_set(&ui.g[1], ram);
    gauge_set(&ui.g[2], disk);
    lv_label_set_text_fmt(ui.status, "conectado · %s", via);
    lv_obj_set_style_text_color(ui.status, lv_color_hex(C_OK), 0);
}

/* full-screen layer, created on first use */
void ui_show_pin(uint32_t pin) {
    if (!pin && !ui.pin) return;
    if (!ui.pin) {
        ui.pin = lv_obj_create(lv_layer_top());
        lv_obj_remove_style_all(ui.pin);
        lv_obj_set_size(ui.pin, BOARD_LCD_W, BOARD_LCD_H);
        lv_obj_set_style_bg_color(ui.pin, lv_color_hex(C_BG), 0);
        lv_obj_set_style_bg_opa(ui.pin, LV_OPA_COVER, 0);
        lv_obj_t *t = label(ui.pin, ui.f28b, C_TEXT, "Parear com o notebook");
        lv_obj_align(t, LV_ALIGN_CENTER, 0, -110);
        ui.pin_digits = label(ui.pin, ui.f72b, C_ACCENT, "");
        lv_obj_align(ui.pin_digits, LV_ALIGN_CENTER, 0, -10);
        lv_obj_t *h = label(ui.pin, ui.f20b, C_MUTED, "Digite este PIN no notebook");
        lv_obj_align(h, LV_ALIGN_CENTER, 0, 80);
    }
    if (!pin) {
        lv_obj_add_flag(ui.pin, LV_OBJ_FLAG_HIDDEN);
        return;
    }
    lv_label_set_text_fmt(ui.pin_digits, "%03u %03u", (unsigned)(pin / 1000), (unsigned)(pin % 1000));
    lv_obj_align(ui.pin_digits, LV_ALIGN_CENTER, 0, -10);
    lv_obj_remove_flag(ui.pin, LV_OBJ_FLAG_HIDDEN);
}

void ui_set_music(const char *state, const char *title, const char *artist) {
    bool show = strcmp(state, "stopped") != 0 && (title[0] || artist[0]);
    if (show != ui.music_shown) layout(show);
    if (!show) return;
    if (strcmp(lv_label_get_text(ui.m_title), title) != 0) lv_label_set_text(ui.m_title, title);
    if (strcmp(lv_label_get_text(ui.m_artist), artist) != 0) lv_label_set_text(ui.m_artist, artist);
    lv_label_set_text(ui.m_toggle, strcmp(state, "playing") == 0 ? LV_SYMBOL_PAUSE : LV_SYMBOL_PLAY);
}

void ui_add_notification(const char *time, const char *app, const char *title, const char *body) {
    if (lv_obj_get_child_count(ui.list) >= MAX_CARDS) lv_obj_delete(lv_obj_get_child(ui.list, -1));
    if (ui.newest) lv_obj_set_style_border_width(ui.newest, 0, 0);

    lv_obj_t *card = lv_obj_create(ui.list);
    lv_obj_set_width(card, lv_pct(100));
    lv_obj_set_height(card, LV_SIZE_CONTENT);
    lv_obj_set_style_bg_color(card, lv_color_hex(C_CARD), 0);
    lv_obj_set_style_radius(card, 12, 0);
    lv_obj_set_style_border_color(card, lv_color_hex(C_ACCENT), 0);
    lv_obj_set_style_border_width(card, 2, 0);
    lv_obj_set_style_pad_all(card, 12, 0);
    lv_obj_set_style_pad_row(card, 4, 0);
    lv_obj_set_flex_flow(card, LV_FLEX_FLOW_COLUMN);
    lv_obj_remove_flag(card, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_remove_flag(card, LV_OBJ_FLAG_CLICKABLE);

    lv_obj_t *head = lv_obj_create(card);
    lv_obj_remove_style_all(head);
    lv_obj_set_size(head, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_t *a = label(head, ui.f16b, C_ACCENT, app[0] ? app : "Sistema");
    lv_obj_set_width(a, 340);
    lv_label_set_long_mode(a, LV_LABEL_LONG_DOT);
    lv_obj_align(a, LV_ALIGN_LEFT_MID, 0, 0);
    lv_obj_t *t = label(head, ui.f16, C_MUTED, time);
    lv_obj_align(t, LV_ALIGN_RIGHT_MID, 0, 0);

    if (title[0]) {
        lv_obj_t *ti = label(card, ui.f20b, C_TEXT, title);
        lv_obj_set_width(ti, lv_pct(100));
        lv_label_set_long_mode(ti, LV_LABEL_LONG_WRAP);
    }
    if (body[0]) {
        lv_obj_t *b = label(card, ui.f16, C_MUTED, body);
        lv_obj_set_width(b, lv_pct(100));
        lv_label_set_long_mode(b, LV_LABEL_LONG_WRAP);
    }

    lv_obj_move_to_index(card, 0);
    lv_obj_scroll_to_y(ui.list, 0, LV_ANIM_ON);
    ui.newest = card;
    update_count();
}
