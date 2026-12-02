/*
 * LVGL allocator (CONFIG_LV_USE_CUSTOM_MALLOC): everything in PSRAM, internal RAM only as a fallback.
 * With plain malloc every block under CONFIG_SPIRAM_MALLOC_ALWAYSINTERNAL (16 KB, kept for the signature's FFT
 * buffers) landed in internal RAM: widget objects, their style lists and the font caches. The Wi-Fi setup
 * screen on top of the app left ~7 KB of it, and the Wi-Fi scan then stalled. The frame buffer and LVGL's
 * render strips are allocated by esp_lvgl_port, not here, and stay in internal DMA memory.
 */
#include <string.h>

#include "esp_heap_caps.h"
#include "lvgl.h"

void lv_mem_init(void) {}
void lv_mem_deinit(void) {}
lv_mem_pool_t lv_mem_add_pool(void *mem, size_t bytes) {
    (void)mem, (void)bytes;
    return NULL;
}
void lv_mem_remove_pool(lv_mem_pool_t pool) { (void)pool; }

void *lv_malloc_core(size_t size) {
    void *p = heap_caps_malloc(size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    return p ? p : heap_caps_malloc(size, MALLOC_CAP_8BIT);
}

void *lv_realloc_core(void *p, size_t new_size) {
    if (!p) return lv_malloc_core(new_size);
    void *n = heap_caps_realloc(p, new_size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    return n ? n : heap_caps_realloc(p, new_size, MALLOC_CAP_8BIT);
}

void lv_free_core(void *p) { heap_caps_free(p); }
void lv_mem_monitor_core(lv_mem_monitor_t *mon_p) { memset(mon_p, 0, sizeof(*mon_p)); }
lv_result_t lv_mem_test_core(void) { return LV_RESULT_OK; }
