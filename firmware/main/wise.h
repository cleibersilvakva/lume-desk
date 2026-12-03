/* The three "Wise" pages (E1 grid, E2 charts, E3 big cover). ui.c owns the data and calls these with the LVGL
 * lock held; each page shows the same data in its own layout. */
#pragma once
#include <stdbool.h>

#include "lvgl.h"

typedef struct {
    const char *time, *app, *title, *body;
} wise_notif_t;

/* tiles: three 480x480 parents (tileview tiles); on_clear: the "Limpar" taps */
void wise_init(lv_obj_t *const tiles[3], lv_event_cb_t on_clear);
void wise_stats(int cpu, int ram, int disk, bool stale);
void wise_link(const char *via, bool stale); /* "USB" or "Bluetooth" */
/* days: "Ter 1|Qua 2|Qui 3" (yesterday, today, tomorrow); may be empty */
void wise_clock(const char *time, const char *date, const char *days);
void wise_music(bool on, bool playing, const char *title, const char *artist);
/* cover: RGB565 image or NULL for the placeholder */
void wise_art(const lv_image_dsc_t *cover);
/* newest first; shown: up to 3; total: all kept */
void wise_notifs(const wise_notif_t *n, int shown, int total);
void wise_weather(const char *city, int temp, const char *kind, const char *cond, const char *detail);
/* hourly forecast: i 0-5 */
void wise_hour(int i, const char *hour, const char *kind, int temp);
