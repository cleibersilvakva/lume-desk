/* Guition ESP32-4848S040: 4.0" 480x480 ST7701S RGB panel + GT911 touch. */
#pragma once
#include "esp_err.h"
#include "lvgl.h"

#define BOARD_LCD_W 480
#define BOARD_LCD_H 480

/* Brings up panel, backlight, touch and the LVGL port. Returns the LVGL display. */
lv_display_t *board_init(void);
