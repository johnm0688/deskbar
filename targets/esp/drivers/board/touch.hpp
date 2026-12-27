#pragma once
#include "board.hpp"
#include "esp_lcd_touch.h"

inline std::function<bool(int&, int&)> read_touch(esp_lcd_touch_handle_t touch) {
    return [touch](int& x, int& y) {
        esp_lcd_touch_point_data_t point[1] = {};
        uint8_t count = 0;
        if (esp_lcd_touch_read_data(touch) != ESP_OK || esp_lcd_touch_get_data(touch, point, &count, 1) != ESP_OK || !count) return false;
        x = point[0].x;
        y = point[0].y;
        return true;
    };
}
