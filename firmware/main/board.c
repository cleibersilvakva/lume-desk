/*
 * Pins from the vendor schematic and Arduino demo (docs: "4.0inch_ESP32-4848S040").
 * RGB565 data bus, 16 lines (see the order note at data_gpio_nums). The ST7701 is configured once over a 3-wire SPI that
 * shares SCK/SDA with the TF slot (IO48/IO47): enable_io_multiplex releases them after init.
 */
#include "board.h"

#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_check.h"
#include "esp_lcd_panel_io.h"
#include "esp_lcd_panel_io_additions.h"
#include "esp_lcd_panel_ops.h"
#include "esp_lcd_panel_rgb.h"
#include "esp_lcd_st7701.h"
#include "esp_lcd_touch_gt911.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_lvgl_port.h"
#include "st7701_init.h"

static const char *TAG = "board";

#define PIN_LCD_CS 39
#define PIN_LCD_SCK 48
#define PIN_LCD_SDA 47
#define PIN_LCD_DE 18
#define PIN_LCD_VSYNC 17
#define PIN_LCD_HSYNC 16
#define PIN_LCD_PCLK 21
#define PIN_LCD_BL 38
#define PIN_TP_SDA 19
#define PIN_TP_SCL 45

static esp_lcd_panel_handle_t lcd_init(void) {
    spi_line_config_t line = {
        .cs_io_type = IO_TYPE_GPIO,
        .cs_gpio_num = PIN_LCD_CS,
        .scl_io_type = IO_TYPE_GPIO,
        .scl_gpio_num = PIN_LCD_SCK,
        .sda_io_type = IO_TYPE_GPIO,
        .sda_gpio_num = PIN_LCD_SDA,
        .io_expander = NULL,
    };
    esp_lcd_panel_io_3wire_spi_config_t io_cfg = ST7701_PANEL_IO_3WIRE_SPI_CONFIG(line, 0);
    esp_lcd_panel_io_handle_t io = NULL;
    ESP_ERROR_CHECK(esp_lcd_new_panel_io_3wire_spi(&io_cfg, &io));

    esp_lcd_rgb_panel_config_t rgb = {
        .clk_src = LCD_CLK_SRC_DEFAULT,
        .data_width = 16,
        .in_color_format = LCD_COLOR_FMT_RGB565,
        .num_fbs = 1,
        .bounce_buffer_size_px = BOARD_LCD_W * 10,
        .dma_burst_size = 64,
        .de_gpio_num = PIN_LCD_DE,
        .pclk_gpio_num = PIN_LCD_PCLK,
        .vsync_gpio_num = PIN_LCD_VSYNC,
        .hsync_gpio_num = PIN_LCD_HSYNC,
        .disp_gpio_num = -1,
        .data_gpio_nums = {
            /* the schematic labels IO4-IO15 as B and IO11-IO0 as R, but the panel (MADCTL BGR) shows them
               swapped: red came out blue. LVGL's low 5 bits (blue) go to the "R" pins. */
            11, 12, 13, 14, 0,    /* B0..B4 */
            8, 20, 3, 46, 9, 10,  /* G0..G5 */
            4, 5, 6, 7, 15,       /* R0..R4 */
        },
        /* porches from the vendor Arduino demo */
        .timings = {
            .pclk_hz = 14 * 1000 * 1000,
            .h_res = BOARD_LCD_W,
            .v_res = BOARD_LCD_H,
            .hsync_front_porch = 10,
            .hsync_pulse_width = 8,
            .hsync_back_porch = 50,
            .vsync_front_porch = 10,
            .vsync_pulse_width = 8,
            .vsync_back_porch = 20,
            .flags.pclk_active_neg = false,
        },
        .flags.fb_in_psram = 1,
    };
    st7701_vendor_config_t vendor = {
        .rgb_config = &rgb,
        .init_cmds = lcd_init_cmds,
        .init_cmds_size = sizeof(lcd_init_cmds) / sizeof(lcd_init_cmds[0]),
        .flags.enable_io_multiplex = 1,
    };
    esp_lcd_panel_dev_config_t dev = {
        .reset_gpio_num = -1,
        .rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB,
        .bits_per_pixel = 18, /* COLMOD 0x66, as in the vendor sequence */
        .vendor_config = &vendor,
    };
    esp_lcd_panel_handle_t panel = NULL;
    ESP_ERROR_CHECK(esp_lcd_new_panel_st7701(io, &dev, &panel));
    ESP_ERROR_CHECK(esp_lcd_panel_reset(panel));
    ESP_ERROR_CHECK(esp_lcd_panel_init(panel));
    return panel;
}

static esp_lcd_touch_handle_t touch_init(void) {
    i2c_master_bus_config_t bus_cfg = {
        .i2c_port = I2C_NUM_0,
        .sda_io_num = PIN_TP_SDA,
        .scl_io_num = PIN_TP_SCL,
        .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = true,
    };
    i2c_master_bus_handle_t bus = NULL;
    ESP_ERROR_CHECK(i2c_new_master_bus(&bus_cfg, &bus));

    /* no RST/INT lines: the GT911 address depends on its power-up state */
    uint16_t addr = ESP_LCD_TOUCH_IO_I2C_GT911_ADDRESS;
    if (i2c_master_probe(bus, addr, 100) != ESP_OK) addr = ESP_LCD_TOUCH_IO_I2C_GT911_ADDRESS_BACKUP;
    if (i2c_master_probe(bus, addr, 100) != ESP_OK) {
        ESP_LOGW(TAG, "GT911 not found on I2C");
        return NULL;
    }
    ESP_LOGI(TAG, "GT911 at 0x%02X", addr);

    esp_lcd_panel_io_i2c_config_t io_cfg = ESP_LCD_TOUCH_IO_I2C_GT911_CONFIG();
    io_cfg.dev_addr = addr;
    io_cfg.scl_speed_hz = 400000;
    esp_lcd_panel_io_handle_t io = NULL;
    ESP_ERROR_CHECK(esp_lcd_new_panel_io_i2c(bus, &io_cfg, &io));

    esp_lcd_touch_io_gt911_config_t gt_cfg = {.dev_addr = addr};
    esp_lcd_touch_config_t tp_cfg = {
        .x_max = BOARD_LCD_W,
        .y_max = BOARD_LCD_H,
        .rst_gpio_num = -1,
        .int_gpio_num = -1,
        .driver_data = &gt_cfg,
    };
    esp_lcd_touch_handle_t tp = NULL;
    if (esp_lcd_touch_new_i2c_gt911(io, &tp_cfg, &tp) != ESP_OK) {
        ESP_LOGW(TAG, "GT911 init failed");
        return NULL;
    }
    return tp;
}

static esp_lcd_panel_handle_t s_panel;

uint16_t *board_frame_buffer(void) {
    void *fb = NULL;
    return s_panel && esp_lcd_rgb_panel_get_frame_buffer(s_panel, 1, &fb) == ESP_OK ? fb : NULL;
}

lv_display_t *board_init(void) {
    gpio_config_t bl = {.pin_bit_mask = 1ULL << PIN_LCD_BL, .mode = GPIO_MODE_OUTPUT};
    gpio_config(&bl);
    gpio_set_level(PIN_LCD_BL, 0);

    esp_lcd_panel_handle_t panel = s_panel = lcd_init();

    lvgl_port_cfg_t port_cfg = ESP_LVGL_PORT_INIT_CONFIG();
    port_cfg.task_affinity = 1;
    port_cfg.task_stack = 12 * 1024;
    ESP_ERROR_CHECK(lvgl_port_init(&port_cfg));

    /* LVGL renders into two small internal-RAM strips and the flush copies them into the PSRAM frame buffer:
     * blending straight into PSRAM (direct mode) competed with the panel's DMA and cost ~5x per frame. */
    lvgl_port_display_cfg_t disp_cfg = {
        .panel_handle = panel,
        .buffer_size = BOARD_LCD_W * 40,
        .double_buffer = true,
        .hres = BOARD_LCD_W,
        .vres = BOARD_LCD_H,
        .color_format = LV_COLOR_FORMAT_RGB565,
        .flags = {.buff_dma = 1, .sw_rotate = 1},
    };
    lvgl_port_display_rgb_cfg_t rgb_cfg = {.flags = {.bb_mode = 1, .avoid_tearing = 0}};
    lv_display_t *disp = lvgl_port_add_disp_rgb(&disp_cfg, &rgb_cfg);
    /* the board stands with its USB cable underneath: the picture turns 90 degrees counter-clockwise on the
     * panel (each strip is rotated in internal RAM before the copy; touch follows the display rotation) */
    lv_display_set_rotation(disp, LV_DISPLAY_ROTATION_90);

    esp_lcd_touch_handle_t tp = touch_init();
    if (tp) {
        lvgl_port_touch_cfg_t t = {.disp = disp, .handle = tp};
        lvgl_port_add_touch(&t);
    }

    gpio_set_level(PIN_LCD_BL, 1);
    ESP_LOGI(TAG, "free internal %u, PSRAM %u", (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
             (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
    return disp;
}
