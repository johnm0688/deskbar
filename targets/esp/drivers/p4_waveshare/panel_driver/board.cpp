#include "board.hpp"
#include "bsp/esp-bsp.h"
#include "bsp/touch.h"
#include "esp_log.h"
#include "profiles.hpp"
#include "touch.hpp"

static_assert(deskbar::supported(BSP_LCD_H_RES, BSP_LCD_V_RES, CONFIG_DESKBAR_DPI), "This panel is too small for Deskbar");

bool board_start(Board& b) {
    b.width = BSP_LCD_H_RES;
    b.height = BSP_LCD_V_RES;
    b.flush = Board::Flush::dsi;
    bsp_lcd_handles_t lcd = {};
    if (bsp_display_new_with_handles(nullptr, &lcd) != ESP_OK) return false;
    b.panel = lcd.panel;
    esp_lcd_panel_disp_on_off(lcd.control ? lcd.control : lcd.panel, true);
    b.brightness = [](int percent) { bsp_display_brightness_set(percent); };
    bsp_display_cfg_t config = {};
    esp_lcd_touch_handle_t touch = nullptr;
    if (bsp_touch_new(&config, &touch) == ESP_OK) b.touch = read_touch(touch);
    return true;
}
