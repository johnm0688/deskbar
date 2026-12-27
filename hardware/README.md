# Hardware

**Nothing here has been tested on a physical board.** Firmware builds for each one, using pin maps and
drivers published by the maker. Test one board fully before buying more.

## Parts for the 8.8-inch bar

| Part | Notes |
|---|---|
| Waveshare ESP32-P4-NANO, with its ESP32-C6 wireless chip | At least 16 MB flash is typical; 8 MB is needed |
| Waveshare 8.8-DSI-TOUCH-A, SKU 33641 | 480 × 1920, used sideways |
| 2-lane MIPI DSI cable and the panel's power lead | Usually supplied with the panel. Check which way round it goes |
| USB-C data cable and a 5 V 3 A supply | A guess until current is measured |

Check current prices and stock yourself. The plan's £80 to £95 was an allowance.

## Simpler choices

The Waveshare ESP32-S3-Touch-LCD-4.3, 5, 5B and 7 have the chip, panel and touch on one board, so they
need only a USB cable. Their backlight only switches on and off, so Deskbar dims by darkening the picture.

`tools/firmware.py list` shows every supported board.

## First power-up

1. Compare the board revision, DSI cable direction and touch connector with the maker's drawing.
2. Run the maker's own example first.
3. Install Deskbar's firmware. Check colours, all four corners, and that a swipe moves the way your finger does.
4. Pair it, then unplug and reconnect it. Turn Wi-Fi off and on.
5. Measure current at full brightness, and temperature after an hour, before relying on one cable.

Record the results in [the test report](../docs/test-report.md). The targets are 100 ms touch feedback and
30 frames a second.

## Case

Not designed. The plan waits for measurements of the real glass, connectors and cable bend. It asks for a
printed fit test first, then a vented PETG case at 20 to 45°, with cable relief and non-slip feet.
