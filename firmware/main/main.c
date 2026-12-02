/* Notebook notifications, CPU/RAM/disk gauges and Spotify on the Guition ESP32-4848S040, over USB serial or BLE. */
#include "ble.h"
#include "board.h"
#include "esp_log.h"
#include "esp_lvgl_port.h"
#include "link.h"
#include "nvs_flash.h"
#include "ui.h"

void app_main(void) {
    /* BLE bonds live in NVS; no auto-erase: it still holds the previous firmware's data */
    esp_err_t err = nvs_flash_init();
    if (err != ESP_OK) ESP_LOGE("main", "nvs_flash_init: %s", esp_err_to_name(err));

    board_init();
    lvgl_port_lock(0);
    ui_init();
    lvgl_port_unlock();
    link_start();
    ble_start();
}
