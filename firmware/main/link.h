#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
/* Protocol lines from the notebook arrive over the CH340 UART (UART0) or BLE (ble.c) and feed the UI. */
void link_start(void);
/* Bytes written by the notebook to the BLE RX characteristic (NimBLE host task). */
void link_rx_ble(const uint8_t *data, size_t len);
/* BLE link encrypted (true) or dropped (false). */
void link_ble_state(bool up);
/* Media button: sends "C<TAB>cmd" to the notebook over UART and BLE. */
void link_send(const char *cmd);
/* Asks the notebook for the album cover with this id, from byte offset ("R<TAB>id<TAB>offset"). */
void link_request_art(const char *id, size_t offset);
