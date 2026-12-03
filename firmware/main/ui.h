#pragma once
#include "lvgl.h"
#include <stdbool.h>
#include <stdint.h>
/* Call with the LVGL port lock held. */
void ui_init(void);
/* via: "USB" or "Bluetooth", shown next to "conectado" */
void ui_set_stats(int cpu, int ram, int disk, const char *via);
/* 6-digit pairing PIN over the whole screen; 0 hides it */
void ui_show_pin(uint32_t pin);
/* state: playing, paused or stopped; the strip hides when stopped */
/* album: may be empty; art: id of the cover the notebook can send (empty: none) */
void ui_set_music(const char *state, const char *title, const char *artist, const char *album, const char *art);
/* a piece of cover "id" at byte offset, base64 of UI_ART x UI_ART RGB565 pixels. No LVGL calls (no lock
 * needed). Returns 1 when the cover the UI asked for is complete (then call ui_art_commit with the lock held),
 * -1 when a piece of it was lost (*resume: the offset to ask for again), 0 otherwise. */
#define UI_ART 240
int ui_art_chunk(const char *id, int offset, const char *b64, size_t *resume);
void ui_art_commit(void);
/* RGB565 copy of the screen for debugging, in a buffer the UI keeps (NULL on failure) */
lv_draw_buf_t *ui_snapshot(void);
/* clock from the notebook (the gadget has no RTC) */
/* days: "Ter 1|Qua 2|Qui 3" (yesterday, today, tomorrow) for the day tiles; may be empty */
void ui_set_clock(const char *time, const char *date, const char *days);
/* current weather; kind: sol, parcial, nublado, chuva, tempestade, neve, noite */
void ui_set_weather(const char *city, const char *temp, const char *kind, const char *cond, const char *detail);
/* hourly column i (0-5) */
void ui_set_hour(int i, const char *hour, const char *kind, const char *temp);
void ui_add_notification(const char *time, const char *app, const char *title, const char *body);
/* one TinyTTF font per (weight, size), shared by all pages */
const lv_font_t *ui_font(bool bold, int px);
/* media button: "prev", "toggle" or "next" to the notebook */
void ui_media(const char *cmd);
/* slide to page 0-2 (E1, E2, E3), as a swipe would */
void ui_set_page(int page);
