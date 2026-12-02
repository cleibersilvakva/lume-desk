#pragma once
#include <stdint.h>
/* Call with the LVGL port lock held. */
void ui_init(void);
/* via: "USB" or "Bluetooth", shown next to "conectado" */
void ui_set_stats(int cpu, int ram, int disk, const char *via);
/* 6-digit pairing PIN over the whole screen; 0 hides it */
void ui_show_pin(uint32_t pin);
/* state: playing, paused or stopped; the strip hides when stopped */
void ui_set_music(const char *state, const char *title, const char *artist);
void ui_add_notification(const char *time, const char *app, const char *title, const char *body);
