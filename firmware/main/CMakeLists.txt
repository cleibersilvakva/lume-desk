set(ASSETS ${CMAKE_CURRENT_LIST_DIR}/../assets)
idf_component_register(
    SRCS "main.c" "board.c" "ui.c" "link.c" "ble.c" "lv_mem_split.c"
    INCLUDE_DIRS "."
    REQUIRES esp_lcd esp_driver_gpio esp_driver_i2c esp_driver_uart esp_timer bt nvs_flash
    EMBED_FILES "${ASSETS}/outfit_regular.ttf" "${ASSETS}/outfit_semibold.ttf"
)
foreach(sym lv_mem_init lv_mem_deinit lv_malloc_core lv_realloc_core lv_free_core lv_mem_monitor_core
            lv_mem_test_core lv_mem_add_pool lv_mem_remove_pool)
    target_link_libraries(${COMPONENT_LIB} INTERFACE "-u ${sym}")
endforeach()
