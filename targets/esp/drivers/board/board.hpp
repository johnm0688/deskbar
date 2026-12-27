// What a display driver provides. Add a screen by writing board_start and a boards/<id>.defaults file.
#pragma once
#include <functional>
#include <string>

#include "esp_lcd_panel_ops.h"

struct Board {
    enum class Flush { immediate, dsi };  // dsi: drawing finishes later, reported by an event
    int width = 0, height = 0;            // the panel's own size, before rotation
    esp_lcd_panel_handle_t panel = nullptr;
    Flush flush = Flush::immediate;
    std::function<bool(int& x, int& y)> touch;       // false when nothing is touching. Empty: touch failed.
    std::function<void(int percent)> brightness;
    std::function<void(const std::string&)> serial;  // emulator only: test commands
};

bool board_start(Board& board);
