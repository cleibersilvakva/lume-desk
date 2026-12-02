#include "esp_heap_caps.h"
#include "ble.h"

#include <string.h>

#include "esp_log.h"
#include "esp_lvgl_port.h"
#include "esp_random.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "link.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include "ui.h"

static const char *TAG = "ble";

#define DEVICE_NAME "notif-gadget"

void ble_store_config_init(void);

/* Nordic UART Service UUIDs (little-endian): 6E400001/2/3-B5A3-F393-E0A9-E50E24DCCA9E */
#define NUS_UUID(b) BLE_UUID128_INIT(0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0, 0x93, 0xf3, 0xa3, 0xb5, b, 0x00, 0x40, 0x6e)
static const ble_uuid128_t svc_uuid = NUS_UUID(0x01);
static const ble_uuid128_t rx_uuid = NUS_UUID(0x02);
static const ble_uuid128_t tx_uuid = NUS_UUID(0x03);

static uint16_t tx_handle;
static uint16_t conn = BLE_HS_CONN_HANDLE_NONE;
static bool subscribed;
static uint8_t own_addr_type;

static void advertise(void);

static int chr_access(uint16_t conn_handle, uint16_t attr_handle, struct ble_gatt_access_ctxt *ctxt, void *arg) {
    if (ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return 0;
    uint8_t buf[512];
    uint16_t len = 0;
    if (ble_hs_mbuf_to_flat(ctxt->om, buf, sizeof(buf), &len) != 0) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    link_rx_ble(buf, len);
    return 0;
}

static const struct ble_gatt_svc_def services[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &svc_uuid.u,
        .characteristics = (struct ble_gatt_chr_def[]){
            {
                .uuid = &rx_uuid.u,
                .access_cb = chr_access,
                .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP | BLE_GATT_CHR_F_WRITE_ENC |
                         BLE_GATT_CHR_F_WRITE_AUTHEN,
            },
            {
                .uuid = &tx_uuid.u,
                .access_cb = chr_access,
                .val_handle = &tx_handle,
                .flags = BLE_GATT_CHR_F_NOTIFY,
            },
            {0},
        },
    },
    {0},
};

static void show_pin(uint32_t pin) {
    if (!lvgl_port_lock(1000)) return;
    ui_show_pin(pin);
    lvgl_port_unlock();
}

static int gap_event(struct ble_gap_event *ev, void *arg) {
    switch (ev->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (ev->connect.status == 0) {
            conn = ev->connect.conn_handle;
            ESP_LOGW(TAG, "connected");
        } else {
            advertise();
        }
        return 0;
    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGW(TAG, "disconnected, reason %d", ev->disconnect.reason);
        conn = BLE_HS_CONN_HANDLE_NONE;
        subscribed = false;
        show_pin(0);
        link_ble_state(false);
        advertise();
        return 0;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertise();
        return 0;
    case BLE_GAP_EVENT_ENC_CHANGE:
        ESP_LOGW(TAG, "encryption %s (%d)", ev->enc_change.status == 0 ? "on" : "failed", ev->enc_change.status);
        show_pin(0);
        if (ev->enc_change.status == 0) link_ble_state(true);
        return 0;
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (ev->subscribe.attr_handle == tx_handle) subscribed = ev->subscribe.cur_notify;
        return 0;
    case BLE_GAP_EVENT_REPEAT_PAIRING: {
        /* the notebook forgot the bond (e.g. "remove device"): drop ours and pair again */
        struct ble_gap_conn_desc desc;
        if (ble_gap_conn_find(ev->repeat_pairing.conn_handle, &desc) == 0) ble_store_util_delete_peer(&desc.peer_id_addr);
        return BLE_GAP_REPEAT_PAIRING_RETRY;
    }
    case BLE_GAP_EVENT_PASSKEY_ACTION:
        if (ev->passkey.params.action == BLE_SM_IOACT_DISP) {
            struct ble_sm_io io = {.action = BLE_SM_IOACT_DISP, .passkey = esp_random() % 1000000};
            show_pin(io.passkey);
            ble_sm_inject_io(ev->passkey.conn_handle, &io);
        }
        return 0;
    default:
        return 0;
    }
}

static void advertise(void) {
    struct ble_hs_adv_fields f = {0};
    f.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    f.name = (uint8_t *)DEVICE_NAME;
    f.name_len = strlen(DEVICE_NAME);
    f.name_is_complete = 1;
    int rc = ble_gap_adv_set_fields(&f);
    if (rc) ESP_LOGE(TAG, "adv fields %d", rc);

    struct ble_hs_adv_fields rsp = {0};
    rsp.uuids128 = &svc_uuid;
    rsp.num_uuids128 = 1;
    rsp.uuids128_is_complete = 1;
    rc = ble_gap_adv_rsp_set_fields(&rsp);
    if (rc) ESP_LOGE(TAG, "scan rsp fields %d", rc);

    struct ble_gap_adv_params p = {.conn_mode = BLE_GAP_CONN_MODE_UND, .disc_mode = BLE_GAP_DISC_MODE_GEN};
    rc = ble_gap_adv_start(own_addr_type, NULL, BLE_HS_FOREVER, &p, gap_event, NULL);
    if (rc && rc != BLE_HS_EALREADY) ESP_LOGE(TAG, "adv start %d", rc);
    else {
        uint8_t a[6] = {0};
        ble_hs_id_copy_addr(own_addr_type, a, NULL);
        ESP_LOGW(TAG, "advertising as %02X:%02X:%02X:%02X:%02X:%02X (type %d), internal RAM free %u", a[5], a[4], a[3],
                 a[2], a[1], a[0], own_addr_type, (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
    }
}

static void on_sync(void) {
    ble_hs_util_ensure_addr(0);
    ble_hs_id_infer_auto(0, &own_addr_type);
    advertise();
}

static void on_reset(int reason) { ESP_LOGE(TAG, "host reset %d", reason); }

static void host_task(void *arg) {
    nimble_port_run();
    nimble_port_freertos_deinit();
}

void ble_send(const char *data, size_t len) {
    if (conn == BLE_HS_CONN_HANDLE_NONE || !subscribed) return;
    struct os_mbuf *om = ble_hs_mbuf_from_flat(data, len);
    if (om) ble_gatts_notify_custom(conn, tx_handle, om);
}

void ble_start(void) {
    ESP_ERROR_CHECK(nimble_port_init());
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
    /* passkey entry: the gadget displays, the notebook types */
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_DISPLAY_ONLY;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 1;
    ble_hs_cfg.sm_sc = 1; /* falls back to legacy pairing with the notebook's BT 4.0 adapter */
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;

    ble_svc_gap_init();
    ble_svc_gatt_init();
    ESP_ERROR_CHECK(ble_gatts_count_cfg(services));
    ESP_ERROR_CHECK(ble_gatts_add_svcs(services));
    ble_svc_gap_device_name_set(DEVICE_NAME);
    ble_store_config_init();
    nimble_port_freertos_init(host_task);
}
