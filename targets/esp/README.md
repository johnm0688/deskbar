# Display firmware

ESP-IDF 5.5.7. The interface in `shared/` is the same code the simulator runs.

```bash
tools/firmware.py list
```

```bash
tools/firmware.py build waveshare-p4-8.8
```

Update files are saved as `build/firmware/deskbar-BOARD.bin`.

| Driver | Boards |
|---|---|
| `p4_waveshare` | Waveshare ESP32-P4 boards with a Waveshare DSI touch panel |
| `p4_function_ev` | Espressif ESP32-P4 Function EV board |
| `s3_rgb` | ESP32-S3 boards with an RGB panel and GT911 touch |
| `qemu` | The emulator used by the tests |

## Add a board

**Same driver, another panel:** copy a file in `boards/`. The first comments name it and give its target,
size and driver. Then set its pixel density and rotation:

```
# My 7-inch board
# target: esp32s3
# size: 800x480
# driver: s3_rgb
CONFIG_DESKBAR_DPI=133
CONFIG_DESKBAR_ROTATION=0
```

Pixel density is √(width² + height²) ÷ diagonal in inches. It keeps touch targets at a usable physical
size, so measure rather than guess. `size` is as mounted, after rotation. Pins and timings for `s3_rgb`
are in `main/Kconfig.projbuild`.

**Another driver:** add `drivers/NAME/panel_driver/` implementing `drivers/board/board.hpp`. Keep the
`static_assert(supported(…))`, which stops a build for a panel that is too small.

Then check every screen at the new size:

```bash
tools/check_layouts.py
```

Flash holds two equal 3.9 MB slots on an 8 MB chip, so an update never overwrites the running version.
