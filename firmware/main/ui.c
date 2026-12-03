/*
 * 480x480 screen: three swipeable pages (wise.c: E1 grid, E2 charts, E3 big cover). This file owns the data the
 * notebook sends (stats, clock, music and its cover, notifications, weather) and hands it to the pages; it also
 * keeps the page dots, the last page across reboots, the pairing PIN and the screenshot.
 */
#include "ui.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"
#include "esp_heap_caps.h"
#include "link.h"
#include "nvs.h"
#include "wise.h"

extern const uint8_t f_regular_start[] asm("_binary_archivo_400_ttf_start");
extern const uint8_t f_regular_end[] asm("_binary_archivo_400_ttf_end");
extern const uint8_t f_semibold_start[] asm("_binary_archivo_600_ttf_start");
extern const uint8_t f_semibold_end[] asm("_binary_archivo_600_ttf_end");

#define C_BG 0x1F2023
#define C_PANEL 0x2C2D32
#define C_TEXT 0xF2F2F0
#define C_MUTED 0x9C9DA3
#define C_YEL 0xFFEE6E
#define STALE_MS 5000
#define HOURS 6
#define ART_BYTES (UI_ART * UI_ART * 2)
#define PAGES 3
#define NOTIF_KEEP 4
#define NOTIF_MAX 99
#define ART_RETRY_MS 6000 /* ask again after this long without a piece (a 240 px cover takes ~20 s on USB) */

static struct {
    const char *via;
    uint32_t last_stats;
    bool stale;
    /* music cover: art_px on screen, art_stage filling up from the link */
    uint8_t *art_px, *art_stage;
    char art_shown[24], art_want[24], art_stage_id[24];
    size_t art_got;
    uint32_t art_req;
    volatile uint32_t art_last; /* tick of the last accepted piece (set from the link task) */
    lv_image_dsc_t art_dsc;
    /* notifications: the newest few, and how many arrived since the last "Limpar" */
    struct {
        char time[8], app[44], title[124], body[200];
    } recent[NOTIF_KEEP];
    int n_recent, n_total;
    /* pairing */
    lv_obj_t *pin, *pin_digits;
    /* pages; the dots show for a moment after each change */
    lv_obj_t *pager, *dots, *dot_i[PAGES];
    int page, state, target;
    /* each page (content) and a photo of it (shot), which slides in its place */
    lv_obj_t *content[PAGES], *shot[PAGES];
    lv_image_dsc_t shot_dsc[PAGES];
    lv_draw_buf_t shot_buf[PAGES];
    bool shot_ok[PAGES], dirty[PAGES];
    uint32_t shot_at[PAGES];
} ui;

/* ---- helpers ----------------------------------------------------------------------------------------------- */

static lv_font_t *ttf(bool bold, int px) {
    const uint8_t *s = bold ? f_semibold_start : f_regular_start, *e = bold ? f_semibold_end : f_regular_end;
    lv_font_t *f = lv_tiny_ttf_create_data_ex(s, e - s, px, LV_FONT_KERNING_NORMAL, 128);
    if (f) f->fallback = &lv_font_montserrat_14;
    return f;
}

/* every page shares one TinyTTF font per (weight, size) */
const lv_font_t *ui_font(bool bold, int px) {
    static struct {
        lv_font_t *f;
        int key;
    } cache[32];
    int key = px * 2 + bold;
    for (int i = 0; i < 32; i++) {
        if (cache[i].key == key) return cache[i].f;
        if (!cache[i].key) {
            cache[i].key = key;
            cache[i].f = ttf(bold, px);
            return cache[i].f;
        }
    }
    return &lv_font_montserrat_14;
}

void ui_media(const char *cmd) { link_send(cmd); }

static lv_obj_t *label(lv_obj_t *parent, const lv_font_t *f, uint32_t color, const char *txt) {
    lv_obj_t *l = lv_label_create(parent);
    lv_obj_set_style_text_font(l, f, 0);
    lv_obj_set_style_text_color(l, lv_color_hex(color), 0);
    lv_label_set_text(l, txt);
    return l;
}

static lv_obj_t *box(lv_obj_t *parent, int x, int y, int w, int h, uint32_t color, int radius) {
    lv_obj_t *o = lv_obj_create(parent);
    lv_obj_remove_style_all(o);
    lv_obj_set_pos(o, x, y);
    lv_obj_set_size(o, w, h);
    lv_obj_set_style_bg_color(o, lv_color_hex(color), 0);
    lv_obj_set_style_bg_opa(o, LV_OPA_COVER, 0);
    lv_obj_set_style_radius(o, radius, 0);
    lv_obj_remove_flag(o, LV_OBJ_FLAG_SCROLLABLE | LV_OBJ_FLAG_CLICKABLE);
    return o;
}

static void show(lv_obj_t *o, bool on) {
    if (on) lv_obj_remove_flag(o, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_add_flag(o, LV_OBJ_FLAG_HIDDEN);
}

static void anim_opa(void *o, int32_t v) { lv_obj_set_style_opa(o, (lv_opa_t)v, 0); }

static void changed(void);

/* ---- music cover ------------------------------------------------------------------------------------------- */

static void art_placeholder(void) {
    ui.art_shown[0] = 0;
    wise_art(NULL);
    changed();
}

void ui_art_commit(void) {
    memcpy(ui.art_px, ui.art_stage, ART_BYTES);
    snprintf(ui.art_shown, sizeof(ui.art_shown), "%s", ui.art_stage_id);
    wise_art(&ui.art_dsc);
    changed();
}

/* ---- notifications ----------------------------------------------------------------------------------------- */

static void recent_push(void) {
    wise_notif_t n[NOTIF_KEEP];
    for (int i = 0; i < ui.n_recent; i++)
        n[i] = (wise_notif_t){ui.recent[i].time, ui.recent[i].app, ui.recent[i].title, ui.recent[i].body};
    wise_notifs(n, ui.n_recent, ui.n_total);
    changed();
}

static void on_clear(lv_event_t *e) {
    (void)e;
    ui.n_recent = ui.n_total = 0;
    recent_push();
}

/* ---- stale link -------------------------------------------------------------------------------------------- */

static void watchdog(lv_timer_t *tm) {
    (void)tm;
    bool stale = ui.last_stats == 0 || lv_tick_elaps(ui.last_stats) > STALE_MS;
    if (stale == ui.stale) return;
    ui.stale = stale;
    wise_link(ui.via, stale);
    if (stale) wise_stats(0, 0, 0, true);
    changed();
}

/* ---- pages: swipe sideways between the three layouts ------------------------------------------------------- */

static void dots_hide(lv_timer_t *t) {
    (void)t;
    lv_anim_t a;
    lv_anim_init(&a);
    lv_anim_set_var(&a, ui.dots);
    lv_anim_set_exec_cb(&a, anim_opa);
    lv_anim_set_values(&a, lv_obj_get_style_opa(ui.dots, 0), 0);
    lv_anim_set_duration(&a, 400);
    lv_anim_start(&a);
}

/* the page dots, for a moment after each change */
static void dots_show(void) {
    static lv_timer_t *t;
    for (int i = 0; i < PAGES; i++) {
        lv_obj_set_width(ui.dot_i[i], i == ui.page ? 18 : 6);
        lv_obj_set_style_bg_opa(ui.dot_i[i], i == ui.page ? LV_OPA_COVER : 110, 0);
    }
    lv_anim_delete(ui.dots, anim_opa);
    lv_obj_set_style_opa(ui.dots, LV_OPA_COVER, 0);
    if (!t) {
        t = lv_timer_create(dots_hide, 2500, NULL);
        lv_timer_set_repeat_count(t, -1);
    }
    lv_timer_reset(t);
}

static void page_save(int page) {
    nvs_handle_t h;
    if (nvs_open("ui", NVS_READWRITE, &h) != ESP_OK) return;
    nvs_set_u8(h, "page", (uint8_t)page);
    nvs_commit(h);
    nvs_close(h);
}

static int page_load(void) {
    nvs_handle_t h;
    uint8_t v = 0;
    if (nvs_open("ui", NVS_READONLY, &h) == ESP_OK) {
        nvs_get_u8(h, "page", &v);
        nvs_close(h);
    }
    return v < PAGES ? v : 0;
}

static void pages_create(lv_obj_t *root) {
    ui.page = page_load();

    ui.dots = lv_obj_create(lv_layer_top());
    lv_obj_remove_style_all(ui.dots);
    lv_obj_set_size(ui.dots, LV_SIZE_CONTENT, 6);
    lv_obj_set_flex_flow(ui.dots, LV_FLEX_FLOW_ROW);
    lv_obj_set_style_pad_column(ui.dots, 5, 0);
    lv_obj_remove_flag(ui.dots, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_SCROLLABLE);
    for (int i = 0; i < PAGES; i++) ui.dot_i[i] = box(ui.dots, 0, 0, 6, 6, C_TEXT, 3);
    lv_obj_align(ui.dots, LV_ALIGN_BOTTOM_MID, 0, -3);
}

/* ---- swipe: photos slide, not the pages --------------------------------------------------------------------- */
/* Redrawing a page costs ~90 ms (rings, text, hatched bars), so a slide that redraws pages every frame runs at
 * ~10 fps. While sliding, photos of the pages move instead: the current one copied from the frame buffer when the
 * slide starts, the others photographed in the background whenever their data changed.
 * The pager scrolls sideways over three slots (previous | current | next) and rests on the middle one; LVGL drags
 * the photos with the finger (and cancels a button press once it moves). On release, past SWIPE_PCT of the screen
 * the slide completes by itself, otherwise it goes back; then the pager recenters on the new page, so the pages
 * wrap around (E3 -> E1 and back). */

#define SHOT_EVERY_MS 3000 /* at most this often per hidden page: a photo blocks the UI for ~90 ms */
#define SWIPE_PCT 20
#define W BOARD_LCD_W
#define OFF_X (2 * W) /* where a page's live content waits, outside the screen (floating: never scrolls) */

enum { IDLE, DRAG, SETTLE };

static int next_of(int p) { return (p + 1) % PAGES; }
static int prev_of(int p) { return (p + PAGES - 1) % PAGES; }

static void changed(void) {
    for (int i = 0; i < PAGES; i++) ui.dirty[i] = true;
}

static void shot_take(int i) {
    if (!ui.shot_buf[i].data) return;
    ui.shot_ok[i] = lv_snapshot_take_to_draw_buf(ui.content[i], LV_COLOR_FORMAT_RGB565, &ui.shot_buf[i]) == LV_RESULT_OK;
    ui.dirty[i] = false;
    ui.shot_at[i] = lv_tick_get();
}

/* the page on screen, from the panel's frame buffer (rotated back), in 16x16 blocks to stay in the cache */
static void shot_from_screen(int i) {
    if (!ui.shot_buf[i].data) return;
    const uint16_t *fb = board_frame_buffer();
    uint16_t *d = (uint16_t *)ui.shot_buf[i].data;
    if (!fb) {
        shot_take(i);
        return;
    }
    for (int by = 0; by < W; by += 16)
        for (int bx = 0; bx < W; bx += 16)
            for (int y = by; y < by + 16; y++)
                for (int x = bx; x < bx + 16; x++) d[y * W + x] = fb[(W - 1 - x) * W + y];
    ui.shot_ok[i] = true;
    ui.dirty[i] = false;
    ui.shot_at[i] = lv_tick_get();
}

/* photos in their slots, the live page out of the way */
static void slide_begin(void) {
    int cur = ui.page, nx = next_of(cur), pv = prev_of(cur);
    ui.state = DRAG;
    shot_from_screen(cur);
    for (int i = 0; i < PAGES; i++)
        if (!ui.shot_ok[i]) shot_take(i); /* only before the first background photo */
    lv_obj_set_x(ui.shot[pv], 0);
    lv_obj_set_x(ui.shot[cur], W);
    lv_obj_set_x(ui.shot[nx], 2 * W);
    for (int i = 0; i < PAGES; i++) show(ui.shot[i], ui.shot_ok[i]);
    lv_obj_set_x(ui.content[cur], OFF_X);
}

/* rest on page p: live content back, pager recentered (which makes the wrap-around) */
static void slide_end(int p) {
    if (p != ui.page) {
        ui.page = p;
        page_save(p);
        dots_show();
    }
    for (int i = 0; i < PAGES; i++) {
        show(ui.shot[i], false);
        lv_obj_set_x(ui.content[i], i == p ? 0 : OFF_X);
    }
    lv_obj_scroll_to_x(ui.pager, W, LV_ANIM_OFF);
    lv_obj_add_flag(ui.pager, LV_OBJ_FLAG_CLICKABLE);
    ui.state = IDLE;
}

static void settle_exec(void *o, int32_t v) { lv_obj_scroll_to_x(o, v, LV_ANIM_OFF); }
static void settle_done(lv_anim_t *a) { slide_end(ui.target); }

/* finish the slide on its own toward x (slot 0, 1 or 2), landing on page target */
static void settle(int x, int target) {
    ui.state = SETTLE;
    ui.target = target;
    lv_obj_remove_flag(ui.pager, LV_OBJ_FLAG_CLICKABLE); /* a touch now must not grab the moving pager */
    int from = lv_obj_get_scroll_x(ui.pager), dist = from > x ? from - x : x - from;
    lv_anim_t a;
    lv_anim_init(&a);
    lv_anim_set_var(&a, ui.pager);
    lv_anim_set_exec_cb(&a, settle_exec);
    lv_anim_set_values(&a, from, x);
    lv_anim_set_duration(&a, 80 + 220 * dist / W);
    lv_anim_set_path_cb(&a, lv_anim_path_ease_out);
    lv_anim_set_completed_cb(&a, settle_done);
    lv_anim_start(&a);
}

static void on_scroll(lv_event_t *e) {
    if (lv_event_get_code(e) == LV_EVENT_SCROLL_BEGIN) {
        if (ui.state == IDLE) slide_begin();
        return;
    }
    if (ui.state != DRAG) return; /* the finger let go */
    int dx = lv_obj_get_scroll_x(ui.pager) - W, th = W * SWIPE_PCT / 100;
    if (dx >= th) settle(2 * W, next_of(ui.page));
    else if (dx <= -th) settle(0, prev_of(ui.page));
    else settle(W, ui.page);
}

/* keeps the hidden pages' photos fresh, one per tick, never while the screen is touched */
static void shots_refresh(lv_timer_t *t) {
    (void)t;
    lv_indev_t *in = lv_indev_get_next(NULL);
    if (ui.state != IDLE || (in && lv_indev_get_state(in) == LV_INDEV_STATE_PRESSED)) return;
    for (int i = 0; i < PAGES; i++)
        if (i != ui.page && (!ui.shot_ok[i] || (ui.dirty[i] && lv_tick_elaps(ui.shot_at[i]) > SHOT_EVERY_MS))) {
            shot_take(i);
            return;
        }
}

static void pager_create(lv_obj_t *root) {
    ui.pager = lv_obj_create(root);
    lv_obj_remove_style_all(ui.pager);
    lv_obj_set_size(ui.pager, W, BOARD_LCD_H);
    lv_obj_set_scroll_dir(ui.pager, LV_DIR_HOR);
    lv_obj_set_scrollbar_mode(ui.pager, LV_SCROLLBAR_MODE_OFF);
    lv_obj_remove_flag(ui.pager, LV_OBJ_FLAG_SCROLL_MOMENTUM | LV_OBJ_FLAG_SCROLL_ELASTIC);
    lv_obj_t *span = box(ui.pager, 0, 0, 3 * W, 1, C_BG, 0); /* the three slots' width */
    lv_obj_set_style_bg_opa(span, LV_OPA_TRANSP, 0);

    const uint32_t stride = W * 2, size = stride * BOARD_LCD_H;
    for (int i = 0; i < PAGES; i++) {
        ui.content[i] = box(ui.pager, OFF_X, 0, W, BOARD_LCD_H, C_BG, 0);
        lv_obj_add_flag(ui.content[i], LV_OBJ_FLAG_FLOATING);
        ui.shot[i] = lv_image_create(ui.pager);
        show(ui.shot[i], false);
        uint8_t *mem = heap_caps_aligned_alloc(64, size, MALLOC_CAP_SPIRAM);
        if (!mem || lv_draw_buf_init(&ui.shot_buf[i], W, BOARD_LCD_H, LV_COLOR_FORMAT_RGB565, stride, mem, size) !=
                        LV_RESULT_OK)
            continue; /* no photo: this page shows blank while sliding */
        ui.shot_dsc[i] = (lv_image_dsc_t){.header = ui.shot_buf[i].header, .data = mem, .data_size = size};
        lv_image_set_src(ui.shot[i], &ui.shot_dsc[i]);
    }
    lv_obj_add_event_cb(ui.pager, on_scroll, LV_EVENT_SCROLL_BEGIN, NULL);
    lv_obj_add_event_cb(ui.pager, on_scroll, LV_EVENT_SCROLL_END, NULL);
    lv_timer_create(shots_refresh, 500, NULL);
}

/* ---- public ------------------------------------------------------------------------------------------------ */

void ui_set_page(int page) {
    if (page < 0 || page >= PAGES || page == ui.page || ui.state != IDLE) return;
    slide_begin();
    settle(page == next_of(ui.page) ? 2 * W : 0, page);
}

void ui_init(void) {
    lv_obj_t *root = lv_screen_active();
    lv_obj_set_style_bg_color(root, lv_color_hex(C_BG), 0);
    lv_obj_remove_flag(root, LV_OBJ_FLAG_SCROLLABLE);
    pages_create(root);
    pager_create(root);

    ui.art_px = heap_caps_calloc(1, ART_BYTES, MALLOC_CAP_SPIRAM);
    ui.art_stage = heap_caps_calloc(1, ART_BYTES, MALLOC_CAP_SPIRAM);
    ui.art_dsc = (lv_image_dsc_t){.header = {.magic = LV_IMAGE_HEADER_MAGIC, .cf = LV_COLOR_FORMAT_RGB565,
                                             .w = UI_ART, .h = UI_ART, .stride = UI_ART * 2},
                                  .data = ui.art_px, .data_size = ART_BYTES};

    wise_init(ui.content, on_clear);
    lv_obj_update_layout(ui.pager);
    slide_end(ui.page);
    dots_show();

    ui.stale = true;
    wise_link(NULL, true);
    lv_timer_create(watchdog, 500, NULL);
}

void ui_set_stats(int cpu, int ram, int disk, const char *via) {
    ui.last_stats = lv_tick_get();
    if (ui.last_stats == 0) ui.last_stats = 1;
    wise_stats(cpu, ram, disk, false);
    changed();
    if (ui.stale || ui.via != via) {
        ui.via = via;
        ui.stale = false;
        wise_link(via, false);
    }
}

void ui_set_clock(const char *time, const char *date, const char *days) {
    wise_clock(time, date, days);
    changed();
}

void ui_set_music(const char *state, const char *title_, const char *artist, const char *album, const char *art) {
    (void)album;
    bool on = strcmp(state, "stopped") != 0 && (title_[0] || artist[0]);
    bool playing = on && strcmp(state, "playing") == 0;
    wise_music(on, playing, title_, artist);
    changed();
    if (!on) return;
    /* cover: ask the notebook for it when it is not the one on screen (new track, or this board rebooted) */
    if (!art[0]) {
        if (ui.art_shown[0]) art_placeholder();
        ui.art_want[0] = 0;
    } else if (strcmp(art, ui.art_shown)) {
        bool fresh = strcmp(art, ui.art_want) != 0;
        if (fresh) art_placeholder();
        uint32_t last = lv_tick_elaps(ui.art_req) < lv_tick_elaps(ui.art_last) ? ui.art_req : ui.art_last;
        if (fresh || lv_tick_elaps(last) > ART_RETRY_MS) {
            /* stalled: resume from what arrived instead of restarting (a restart never finishes if it keeps
             * getting cut, e.g. by a screenshot that stops the UART reader) */
            size_t from = !fresh && !strcmp(ui.art_stage_id, art) ? ui.art_got : 0;
            snprintf(ui.art_want, sizeof(ui.art_want), "%s", art);
            ui.art_req = lv_tick_get();
            link_request_art(art, from);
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
    ui.art_last = lv_tick_get();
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
    wise_weather(city, atoi(temp), kind, cond, detail);
    changed();
}

void ui_set_hour(int i, const char *hour, const char *kind, const char *temp) {
    if (i < 0 || i >= HOURS) return;
    wise_hour(i, hour, kind, atoi(temp));
    changed();
}

void ui_add_notification(const char *time, const char *app, const char *ttl, const char *body) {
    if (!app[0]) app = "Sistema";
    if (!ttl[0]) ttl = app;
    memmove(&ui.recent[1], &ui.recent[0], sizeof(ui.recent[0]) * (NOTIF_KEEP - 1));
    snprintf(ui.recent[0].time, sizeof(ui.recent[0].time), "%s", time);
    snprintf(ui.recent[0].app, sizeof(ui.recent[0].app), "%s", app);
    snprintf(ui.recent[0].title, sizeof(ui.recent[0].title), "%s", ttl);
    snprintf(ui.recent[0].body, sizeof(ui.recent[0].body), "%s", body);
    if (ui.n_recent < NOTIF_KEEP) ui.n_recent++;
    if (ui.n_total < NOTIF_MAX) ui.n_total++;
    recent_push();
}

void ui_show_pin(uint32_t pin) {
    if (!pin && !ui.pin) return;
    if (!ui.pin) {
        ui.pin = lv_obj_create(lv_layer_top());
        lv_obj_remove_style_all(ui.pin);
        lv_obj_set_size(ui.pin, BOARD_LCD_W, BOARD_LCD_H);
        lv_obj_set_style_bg_color(ui.pin, lv_color_hex(C_BG), 0);
        lv_obj_set_style_bg_opa(ui.pin, LV_OPA_COVER, 0);
        lv_obj_t *t = label(ui.pin, ui_font(true, 15), C_MUTED, "Parear com o notebook");
        lv_obj_align(t, LV_ALIGN_CENTER, 0, -100);
        ui.pin_digits = label(ui.pin, ui_font(true, 72), C_YEL, "");
        lv_obj_t *h = label(ui.pin, ui_font(true, 20), C_TEXT, "Digite este PIN no notebook");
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
