// Espressif's emulator. On the serial port, "@TAP x y" touches the screen and "@SHOT" prepares a picture.
#include "board.hpp"

#include <cstdio>
#include <cstring>

#include "esp_lcd_panel_interface.h"
#include "esp_lcd_qemu_rgb.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "profiles.hpp"

static_assert(deskbar::supported(CONFIG_DESKBAR_QEMU_WIDTH, CONFIG_DESKBAR_QEMU_HEIGHT, CONFIG_DESKBAR_DPI), "This panel is too small for Deskbar");

static int tap_x, tap_y;
static int64_t tap_until;
static uint16_t* pixels;
static TaskHandle_t picture;

static esp_err_t draw(esp_lcd_panel_t*, int x0, int y0, int x1, int y1, const void* data) {
    for (int y = y0; y < y1; ++y)
        std::memcpy(pixels + y * CONFIG_DESKBAR_QEMU_WIDTH + x0, static_cast<const uint16_t*>(data) + (y - y0) * (x1 - x0), (x1 - x0) * 2);
    return ESP_OK;
}

bool board_start(Board& b) {
    b.width = CONFIG_DESKBAR_QEMU_WIDTH;
    b.height = CONFIG_DESKBAR_QEMU_HEIGHT;
    esp_lcd_rgb_qemu_config_t config = {};
    config.width = b.width;
    config.height = b.height;
    config.bpp = RGB_QEMU_BPP_16;
    if (esp_lcd_new_rgb_qemu(&config, &b.panel) != ESP_OK) return false;
    esp_lcd_rgb_qemu_get_frame_buffer(b.panel, reinterpret_cast<void**>(&pixels));
    b.panel->draw_bitmap = draw;
    // Each refresh waits until the emulator is asked for a picture, so it must not hold up the interface.
    // Refreshing all the time sometimes crashes the emulator during an update.
    xTaskCreatePinnedToCore([](void* panel) {
        for (;;) {
            ulTaskNotifyTake(pdFALSE, portMAX_DELAY);
            esp_lcd_rgb_qemu_refresh(static_cast<esp_lcd_panel_handle_t>(panel));
        }
    }, "picture", 3072, b.panel, 0, &picture, 1);
    b.touch = [](int& x, int& y) { x = tap_x; y = tap_y; return esp_timer_get_time() < tap_until; };
    b.serial = [](const std::string& line) {
        if (std::sscanf(line.c_str(), "@TAP %d %d", &tap_x, &tap_y) == 2) tap_until = esp_timer_get_time() + 250000;
        if (line.find("@SHOT") != std::string::npos) xTaskNotifyGive(picture);
    };
    return true;
}
