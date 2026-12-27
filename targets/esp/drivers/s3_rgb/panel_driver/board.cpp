// A 16-bit parallel panel with GT911 touch. Pins and timing come from the board's settings file.
#include "board.hpp"

#include <cstdio>

#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_lcd_panel_rgb.h"
#include "esp_lcd_touch_gt911.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "profiles.hpp"
#include "touch.hpp"

static_assert(deskbar::supported(CONFIG_DESKBAR_RGB_WIDTH, CONFIG_DESKBAR_RGB_HEIGHT, CONFIG_DESKBAR_DPI), "This panel is too small for Deskbar");

static int numbers(const char* text, int* out, int most) {
    int n = 0, used = 0;
    while (n < most && std::sscanf(text, " %d%n", &out[n], &used) == 1) {
        ++n;
        text += used;
        if (*text != ',') break;
        ++text;
    }
    return n;
}

#if CONFIG_DESKBAR_RGB_CH422G
static i2c_master_dev_handle_t outputs;
static uint8_t levels = 0xff;
static void set_output(int bit, bool on) {
    levels = on ? levels | 1 << bit : levels & ~(1 << bit);
    i2c_master_transmit(outputs, &levels, 1, 100);
}
constexpr int touch_reset = 1, backlight = 2, panel_reset = 3;
#endif

static void wait(int ms) { vTaskDelay(pdMS_TO_TICKS(ms)); }

bool board_start(Board& b) {
    int i2c[2], h[3], v[3], control[4], data[16];
    if (numbers(CONFIG_DESKBAR_RGB_I2C_PINS, i2c, 2) != 2 || numbers(CONFIG_DESKBAR_RGB_HSYNC, h, 3) != 3 ||
        numbers(CONFIG_DESKBAR_RGB_VSYNC, v, 3) != 3 || numbers(CONFIG_DESKBAR_RGB_CONTROL_PINS, control, 4) != 4 ||
        numbers(CONFIG_DESKBAR_RGB_DATA_PINS, data, 16) != 16) {
        ESP_LOGE("board", "A pin or timing list in this board's settings is incomplete");
        return false;
    }
    b.width = CONFIG_DESKBAR_RGB_WIDTH;
    b.height = CONFIG_DESKBAR_RGB_HEIGHT;

    i2c_master_bus_config_t bus_config = {};
    bus_config.i2c_port = I2C_NUM_0;
    bus_config.sda_io_num = static_cast<gpio_num_t>(i2c[0]);
    bus_config.scl_io_num = static_cast<gpio_num_t>(i2c[1]);
    bus_config.clk_source = I2C_CLK_SRC_DEFAULT;
    bus_config.glitch_ignore_cnt = 7;
    bus_config.flags.enable_internal_pullup = true;
    i2c_master_bus_handle_t bus = nullptr;
    if (i2c_new_master_bus(&bus_config, &bus) != ESP_OK) return false;

#if CONFIG_DESKBAR_RGB_CH422G
    i2c_device_config_t device = {};
    device.scl_speed_hz = 400000;
    device.device_address = 0x24;  // mode register: outputs on
    i2c_master_dev_handle_t mode = nullptr;
    const uint8_t enable = 1;
    if (i2c_master_bus_add_device(bus, &device, &mode) != ESP_OK || i2c_master_transmit(mode, &enable, 1, 100) != ESP_OK) return false;
    device.device_address = 0x38;  // output register
    if (i2c_master_bus_add_device(bus, &device, &outputs) != ESP_OK) return false;
    set_output(backlight, false);
    set_output(panel_reset, false);
    wait(10);
    set_output(panel_reset, true);
    wait(100);
#endif

    esp_lcd_rgb_panel_config_t config = {};
    config.clk_src = LCD_CLK_SRC_DEFAULT;
    config.timings.pclk_hz = CONFIG_DESKBAR_RGB_CLOCK_HZ;
    config.timings.h_res = b.width;
    config.timings.v_res = b.height;
    config.timings.hsync_pulse_width = h[0];
    config.timings.hsync_back_porch = h[1];
    config.timings.hsync_front_porch = h[2];
    config.timings.vsync_pulse_width = v[0];
    config.timings.vsync_back_porch = v[1];
    config.timings.vsync_front_porch = v[2];
#if CONFIG_DESKBAR_RGB_FALLING_EDGE
    config.timings.flags.pclk_active_neg = true;
#endif
    config.data_width = 16;
    config.bits_per_pixel = 16;
    config.num_fbs = 1;
    config.bounce_buffer_size_px = b.width * 10;  // Keeps the picture steady while flash or PSRAM is busy.
    config.hsync_gpio_num = control[0];
    config.vsync_gpio_num = control[1];
    config.de_gpio_num = control[2];
    config.pclk_gpio_num = control[3];
    config.disp_gpio_num = -1;
    for (int i = 0; i < 16; ++i) config.data_gpio_nums[i] = data[i];
    config.flags.fb_in_psram = true;
    if (esp_lcd_new_rgb_panel(&config, &b.panel) != ESP_OK || esp_lcd_panel_reset(b.panel) != ESP_OK || esp_lcd_panel_init(b.panel) != ESP_OK) return false;

#if CONFIG_DESKBAR_RGB_CH422G
    set_output(backlight, true);  // This can only be switched, so the interface dims by darkening the picture.
#elif CONFIG_DESKBAR_RGB_BACKLIGHT >= 0
    gpio_set_direction(static_cast<gpio_num_t>(CONFIG_DESKBAR_RGB_BACKLIGHT), GPIO_MODE_OUTPUT);
    gpio_set_level(static_cast<gpio_num_t>(CONFIG_DESKBAR_RGB_BACKLIGHT), 1);
#endif

    // Holding the interrupt low through reset selects the GT911's first address.
#if CONFIG_DESKBAR_RGB_CH422G && CONFIG_DESKBAR_RGB_TOUCH_INT >= 0
    const auto interrupt = static_cast<gpio_num_t>(CONFIG_DESKBAR_RGB_TOUCH_INT);
    gpio_set_direction(interrupt, GPIO_MODE_OUTPUT);
    gpio_set_level(interrupt, 0);
    wait(10);
    set_output(touch_reset, false);
    wait(100);
    set_output(touch_reset, true);
    wait(200);
    gpio_reset_pin(interrupt);
#endif
    esp_lcd_panel_io_i2c_config_t io_config = {};
    io_config.dev_addr = i2c_master_probe(bus, 0x5d, 100) == ESP_OK ? 0x5d : 0x14;
    io_config.control_phase_bytes = 1;
    io_config.lcd_cmd_bits = 16;
    io_config.flags.disable_control_phase = true;
    io_config.scl_speed_hz = 400000;
    esp_lcd_panel_io_handle_t io = nullptr;
    esp_lcd_touch_config_t touch_config = {};
    touch_config.x_max = b.width;
    touch_config.y_max = b.height;
    touch_config.rst_gpio_num = GPIO_NUM_NC;
    touch_config.int_gpio_num = GPIO_NUM_NC;
    esp_lcd_touch_handle_t touch = nullptr;
    if (esp_lcd_new_panel_io_i2c(bus, &io_config, &io) == ESP_OK && esp_lcd_touch_new_i2c_gt911(io, &touch_config, &touch) == ESP_OK)
        b.touch = read_touch(touch);
    return true;
}
