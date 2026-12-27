// Small pieces the firmware needs, kept here so they can be tested on a computer.
#pragma once
#include <cstdint>

namespace deskbar {

// Maps between the interface and a panel mounted turned clockwise by 0, 90, 180 or 270 degrees.
struct Rotation {
    int degrees, width, height;  // the panel's own size
    constexpr bool turned() const { return degrees == 90 || degrees == 270; }
    constexpr int ui_width() const { return turned() ? height : width; }
    constexpr int ui_height() const { return turned() ? width : height; }
    struct Point { int x, y; };
    constexpr Point to_panel(int x, int y) const {
        switch (degrees) {
            case 90: return {width - 1 - y, x};
            case 180: return {width - 1 - x, height - 1 - y};
            case 270: return {y, height - 1 - x};
            default: return {x, y};
        }
    }
    constexpr Point to_ui(int x, int y) const {
        switch (degrees) {
            case 90: return {y, width - 1 - x};
            case 180: return {width - 1 - x, height - 1 - y};
            case 270: return {height - 1 - y, x};
            default: return {x, y};
        }
    }
    // Turns a drawn area of w x h pixels. `to` receives it in panel order.
    void turn(const uint16_t* from, uint16_t* to, int w, int h) const {
        constexpr int block = 16;  // Keeps both buffers in cache.
        for (int by = 0; by < h; by += block)
            for (int bx = 0; bx < w; bx += block)
                for (int y = by; y < h && y < by + block; ++y)
                    for (int x = bx; x < w && x < bx + block; ++x) {
                        const uint16_t p = from[y * w + x];
                        if (degrees == 90) to[x * h + (h - 1 - y)] = p;
                        else if (degrees == 270) to[(w - 1 - x) * h + y] = p;
                        else if (degrees == 180) to[(h - 1 - y) * w + (w - 1 - x)] = p;
                        else to[y * w + x] = p;
                    }
    }
};

// Wait before reconnect attempt n (from 0): 1 s doubling to 30 s, varied so displays do not all return at once.
constexpr int64_t backoff_ms(int attempt, uint32_t random) {
    const int64_t top = attempt >= 5 ? 30000 : 1000LL << (attempt < 0 ? 0 : attempt);
    const int64_t wait = top / 2 + random % (top / 2 + 1);
    return wait < 1000 ? 1000 : wait;
}

}  // namespace deskbar
