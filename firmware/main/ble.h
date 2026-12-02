#pragma once
#include <stdbool.h>
#include <stddef.h>
/*
 * BLE peripheral "notif-gadget" with a Nordic-UART-style service: the notebook writes protocol lines to RX
 * and gets the media-button lines as TX notifications. RX needs an encrypted, authenticated link: the first
 * time, the gadget shows a 6-digit PIN that is typed on the notebook (passkey entry, bonded in NVS).
 */
void ble_start(void);
/* Sends one protocol line (newline included) if a bonded notebook is connected and subscribed. */
void ble_send(const char *data, size_t len);
