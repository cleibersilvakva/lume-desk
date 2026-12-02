/*
 * Line protocol from the notebook (UTF-8, fields separated by TAB, one message per line):
 *   S<TAB>cpu<TAB>ram<TAB>disk          percentages 0-100
 *   N<TAB>hh:mm<TAB>app<TAB>title<TAB>body
 *   M<TAB>playing|paused|stopped<TAB>title<TAB>artist   Spotify, resent every 2 s
 * And back to the notebook, from the media buttons:
 *   C<TAB>prev|toggle|next
 * The host strips TABs and newlines from the fields. Anything else (e.g. echoed logs) is ignored.
 * The same lines come over USB (UART0) or BLE; each source has its own line buffer.
 */
#include "link.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ble.h"
#include "driver/uart.h"
#include "esp_lvgl_port.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "ui.h"

#define LINK_LINE_MAX 1024

typedef struct {
    char line[LINK_LINE_MAX];
    size_t len;
    const char *via;
} rx_t;

static rx_t usb_rx = {.via = "USB"}, ble_rx = {.via = "Bluetooth"};

static int split(char *s, char **f, int max) {
    int n = 0;
    f[n++] = s;
    for (char *p = s; *p && n < max; p++)
        if (*p == '\t') {
            *p = 0;
            f[n++] = p + 1;
        }
    return n;
}

static void handle(char *line, const char *via) {
    char *f[5];
    int n = split(line, f, 5);
    if (!lvgl_port_lock(1000)) return;
    if (n == 4 && strcmp(f[0], "S") == 0) ui_set_stats(atoi(f[1]), atoi(f[2]), atoi(f[3]), via);
    else if (n == 4 && strcmp(f[0], "M") == 0) ui_set_music(f[1], f[2], f[3]);
    else if (n == 5 && strcmp(f[0], "N") == 0) ui_add_notification(f[1], f[2], f[3], f[4]);
    lvgl_port_unlock();
}

static void feed(rx_t *rx, const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        char c = (char)data[i];
        if (c == '\n') {
            rx->line[rx->len] = 0;
            if (rx->len && rx->line[rx->len - 1] == '\r') rx->line[rx->len - 1] = 0;
            if (rx->len) handle(rx->line, rx->via);
            rx->len = 0;
        } else if (rx->len < LINK_LINE_MAX - 1) {
            rx->line[rx->len++] = c;
        }
    }
}

void link_rx_ble(const uint8_t *data, size_t len) { feed(&ble_rx, data, len); }

void link_ble_state(bool up) {
    if (!up) ble_rx.len = 0;
}

static void uart_task(void *arg) {
    uint8_t buf[128];
    for (;;) {
        int r = uart_read_bytes(UART_NUM_0, buf, sizeof(buf), pdMS_TO_TICKS(100));
        if (r > 0) feed(&usb_rx, buf, r);
    }
}

void link_send(const char *cmd) {
    char line[32];
    int len = snprintf(line, sizeof(line), "C\t%s\n", cmd);
    /* logs share the UART; a fresh line first keeps the command on a line of its own */
    uart_write_bytes(UART_NUM_0, "\n", 1);
    uart_write_bytes(UART_NUM_0, line, len);
    ble_send(line, len);
}

void link_start(void) {
    /* the console already configured UART0 at 115200; only the RX driver is added */
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 4096, 0, 0, NULL, 0));
    xTaskCreatePinnedToCore(uart_task, "link", 6144, NULL, 5, NULL, 0);
}
