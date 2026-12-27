// Panels the interface is laid out and tested for. Sizes are as mounted, after rotation.
// Firmware boards with other panels can set any size and density: see targets/esp/README.md.
#pragma once
#include <array>
#include <string_view>

namespace deskbar {

struct Profile {
    std::string_view id, name;
    int width, height, dpi;
};

inline constexpr std::array profiles{
    Profile{"bar-8.8", "8.8-inch bar, 1920 x 480", 1920, 480, 225},
    Profile{"bar-7.9", "7.9-inch bar, 1280 x 400", 1280, 400, 170},
    Profile{"wide-10.1", "10.1-inch, 1280 x 800", 1280, 800, 149},
    Profile{"wide-8", "8-inch, 1280 x 800", 1280, 800, 189},
    Profile{"wide-7-720p", "7-inch, 1280 x 720", 1280, 720, 210},
    Profile{"wide-7-hd", "7-inch, 1024 x 600", 1024, 600, 170},
    Profile{"wide-7", "7-inch, 800 x 480", 800, 480, 133},
    Profile{"wide-4.3", "4.3-inch, 800 x 480", 800, 480, 217},
    Profile{"square-4-hd", "4-inch, 720 x 720", 720, 720, 255},
    Profile{"square-4", "4-inch, 480 x 480", 480, 480, 170},
    Profile{"tall-10.1", "10.1-inch upright, 800 x 1280", 800, 1280, 149},
    Profile{"tall-5", "5-inch upright, 720 x 1280", 720, 1280, 294},
    Profile{"tall-4.3", "4.3-inch upright, 480 x 800", 480, 800, 217},
    Profile{"tall-bar", "8.8-inch bar upright, 480 x 1920", 480, 1920, 225},
};

// A panel must show the longest command that can be approved, and its folder, in full at a readable
// size with 7 mm buttons. tools/check_layouts.py tests that; this is the size it takes.
constexpr bool supported(int width, int height, int dpi) {
    const int small = width < height ? width : height, large = width < height ? height : width;
    return dpi > 0 && small >= 400 && large <= 4096 && small * 254 >= 520 * dpi && large * 254 >= 700 * dpi;
}

}  // namespace deskbar
