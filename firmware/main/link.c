/*
 * Line protocol from the notebook (UTF-8, fields separated by TAB, one message per line):
 *   S<TAB>cpu<TAB>ram<TAB>disk          percentages 0-100
 *   N<TAB>hh:mm<TAB>app<TAB>title<TAB>body
 *   M<TAB>playing|paused|stopped<TAB>title<TAB>artist[<TAB>album<TAB>art id]   Spotify, resent every 2 s
 *   A<TAB>art id<TAB>byte offset<TAB>base64        a piece of the album cover (UI_ART x UI_ART RGB565)
 *   X                                              screenshot: replies "SNAP 480 480" + raw RGB565 (USB only)
 *   P<TAB>page                                     show page 0-3 (for screenshots; a swipe does the same)
 *   T<TAB>hh:mm<TAB>date[<TAB>days]                      clock (no RTC on the board); days: "Ter 1|Qua 2|Qui 3"
 *   W<TAB>city<TAB>temp<TAB>kind<TAB>condition<TAB>detail  current weather
 *   H<TAB>i<TAB>hour<TAB>kind<TAB>temp                    hourly forecast column i (0-5)
 * And back to the notebook, from the media buttons:
 *   C<TAB>prev|toggle|next
 *   R<TAB>art id<TAB>offset                        "send me this cover from offset" (new track, reboot, lost piece)
 * Every line, both ways, ends with <TAB>~xx: CRC-8 (poly 0x07) of the bytes before it, in hex; a line that does
 * not match is dropped (the CH340 link loses and garbles bytes now and then).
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
#include "freertos/ringbuf.h"
#include "freertos/task.h"
#include "ui.h"

#define LINK_LINE_MAX 2048

typedef struct {
    char line[LINK_LINE_MAX];
    size_t len;
    const char *via;
} rx_t;

static rx_t usb_rx = {.via = "USB"}, ble_rx = {.via = "Bluetooth"};
/* checked lines waiting for the LVGL task: the reader never waits for the UI lock (a frame can hold it for
 * 100+ ms; waiting per line let the 16 KB RX buffer overflow during a cover transfer) */
static RingbufHandle_t pending;

static uint8_t crc8(const char *s, size_t n) {
    uint8_t c = 0;
    while (n--) {
        c ^= (uint8_t)*s++;
        for (int b = 0; b < 8; b++) c = c & 0x80 ? (uint8_t)(c << 1) ^ 0x07 : (uint8_t)(c << 1);
    }
    return c;
}

/* strips and checks the "<TAB>~xx" suffix */
static bool crc_ok(char *line, size_t len) {
    if (len < 4 || line[len - 4] != '\t' || line[len - 3] != '~') return false;
    char hex[3] = {line[len - 2], line[len - 1], 0}, *end;
    unsigned long want = strtoul(hex, &end, 16);
    if (*end) return false;
    line[len - 4] = 0;
    return crc8(line, len - 4) == want;
}

/* a dropped line, in the log the notebook keeps (it records lines starting with "E (") */
static void drop_report(const char *why, const char *line) {
    /* at most one every 200 ms: the report shares the UART, and a burst of them slows the reader further */
    static TickType_t last;
    if (xTaskGetTickCount() - last < pdMS_TO_TICKS(200)) return;
    last = xTaskGetTickCount();
    char msg[96];
    int len = snprintf(msg, sizeof(msg), "\nE (link) descartada (%s): %.60s\n", why, line);
    for (int i = 1; i < len - 1; i++)
        if (msg[i] == '\t') msg[i] = '|';
    uart_write_bytes(UART_NUM_0, msg, len);
}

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

/* a cover id is empty or 10 hex digits; anything else means bytes were lost and the line is mangled */
static bool art_id_ok(const char *id) {
    size_t n = strlen(id);
    if (n != 0 && n != 10) return false;
    for (size_t i = 0; i < n; i++)
        if (!((id[i] >= '0' && id[i] <= '9') || (id[i] >= 'a' && id[i] <= 'f'))) return false;
    return true;
}

static void snapshot(void) {
    if (!lvgl_port_lock(2000)) return;
    lv_draw_buf_t *b = ui_snapshot();
    lvgl_port_unlock();
    char head[32];
    int len = snprintf(head, sizeof(head), "\nSNAP %d %d\n", b ? (int)b->header.w : 0, b ? (int)b->header.h : 0);
    uart_write_bytes(UART_NUM_0, head, len);
    /* the buffer is only rewritten by the next X, handled by this same task after this one */
    if (b)
        for (uint32_t y = 0; y < b->header.h; y++)
            uart_write_bytes(UART_NUM_0, b->data + y * b->header.stride, b->header.w * 2);
    uart_wait_tx_done(UART_NUM_0, portMAX_DELAY);
}

/* LVGL task, lock held (an lv_timer): the lines that change the UI */
static void apply(char *line, const char *via) {
    char *f[7];
    int n = split(line, f, 7);
    if (n == 4 && strcmp(f[0], "S") == 0) ui_set_stats(atoi(f[1]), atoi(f[2]), atoi(f[3]), via);
    else if (n >= 4 && strcmp(f[0], "M") == 0 && art_id_ok(n > 5 ? f[5] : "")) ui_set_music(f[1], f[2], f[3], n > 4 ? f[4] : "", n > 5 ? f[5] : "");
    else if (n == 5 && strcmp(f[0], "N") == 0) ui_add_notification(f[1], f[2], f[3], f[4]);
    else if ((n == 3 || n == 4) && strcmp(f[0], "T") == 0) ui_set_clock(f[1], f[2], n == 4 ? f[3] : "");
    else if (n == 6 && strcmp(f[0], "W") == 0) ui_set_weather(f[1], f[2], f[3], f[4], f[5]);
    else if (n == 5 && strcmp(f[0], "H") == 0) ui_set_hour(atoi(f[1]), f[2], f[3], f[4]);
    else if (n == 2 && strcmp(f[0], "P") == 0) ui_set_page(atoi(f[1]));
}

static void drain(lv_timer_t *t) {
    (void)t;
    for (int i = 0; i < 16; i++) { /* a few per tick: the UI keeps drawing between batches */
        size_t len;
        char *item = xRingbufferReceive(pending, &len, 0);
        if (!item) return;
        /* item: via flag ('U' or 'B') + line + NUL */
        apply(item + 1, item[0] == 'B' ? ble_rx.via : usb_rx.via);
        vRingbufferReturnItem(pending, item);
    }
}

/* reader task (USB) or NimBLE task: a checked line */
static void handle(char *line, const char *via) {
    if (strcmp(line, "X") == 0 && via == usb_rx.via) {
        snapshot();
        return;
    }
    if (line[0] == 'A' && line[1] == '\t') {
        char *f[4];
        if (split(line, f, 4) != 4) return;
        /* decoded right here, no lock: a cover is ~190 lines in a row */
        size_t resume;
        int r = ui_art_chunk(f[1], atoi(f[2]), f[3], &resume);
        if (r > 0 && lvgl_port_lock(1000)) {
            ui_art_commit();
            lvgl_port_unlock();
        } else if (r < 0) {
            static TickType_t last;  /* a piece was dropped: ask for the rest, at most once a second */
            if (xTaskGetTickCount() - last > pdMS_TO_TICKS(1000)) {
                last = xTaskGetTickCount();
                link_request_art(f[1], resume);
            }
        }
        return;
    }
    size_t len = strlen(line);
    char *item = NULL; /* written in place: no 2 KB copy on the (BLE) caller's stack */
    if (xRingbufferSendAcquire(pending, (void **)&item, len + 2, 0) != pdTRUE) {
        drop_report("fila", line);
        return;
    }
    item[0] = via == ble_rx.via ? 'B' : 'U';
    memcpy(item + 1, line, len + 1);
    xRingbufferSendComplete(pending, item);
}

static void feed(rx_t *rx, const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        char c = (char)data[i];
        if (c == '\n') {
            rx->line[rx->len] = 0;
            if (rx->len && rx->line[rx->len - 1] == '\r') rx->line[rx->len - 1] = 0;
            if (rx->len && crc_ok(rx->line, strlen(rx->line))) handle(rx->line, rx->via);
            else if (rx->len) drop_report("crc", rx->line);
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

/* body without newline; adds the CRC suffix */
static void send_line(const char *body) {
    char line[80];
    int len = snprintf(line, sizeof(line), "\n%s\t~%02x\n", body, crc8(body, strlen(body)));
    /* logs share the UART; the leading newline keeps the message on a line of its own */
    uart_write_bytes(UART_NUM_0, line, len);
    ble_send(line + 1, len - 1);
}

void link_request_art(const char *id, size_t offset) {
    char body[56];
    snprintf(body, sizeof(body), "R\t%.32s\t%u", id, (unsigned)offset);
    send_line(body);
}

void link_send(const char *cmd) {
    char body[32];
    snprintf(body, sizeof(body), "C\t%s", cmd);
    send_line(body);
}

void link_start(void) {
    /* the console already configured UART0 at 115200; only the RX driver is added. 16 KB of RX buffer: with
     * 4 KB, lines were lost (and the next one glued to a cut one) while the UI was busy during a cover transfer */
    pending = xRingbufferCreate(8192, RINGBUF_TYPE_NOSPLIT);
    lvgl_port_lock(0);
    lv_timer_create(drain, 15, NULL);
    lvgl_port_unlock();
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 16384, 0, 0, NULL, 0));
    /* The notebook may have been sending since the board reset (opening the port resets it): with no driver
     * yet, the RX FIFO overflowed, and an overflowed FIFO keeps losing bytes in every later line until it is
     * reset. Seen as minutes of CRC failures after a reboot during a cover transfer. */
    uart_flush_input(UART_NUM_0);
    xTaskCreatePinnedToCore(uart_task, "link", 16384, /* the screenshot renders the whole screen on this stack */ NULL, 5, NULL, 0);
}
