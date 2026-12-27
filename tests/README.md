# Tests

| Command | Checks |
|---|---|
| `ctest --test-dir build` | Display state, limits, pairing and timers |
| `swift test --package-path apps/mac` | Decisions, hooks, installer, providers and settings |
| `tools/check_layouts.py` | Every screen on every panel size: cut text, small or overlapping controls, 2 MB memory limit |
| `tools/golden.py` | Pictures of all 20 screens against the approved ones. Needs Pillow |
| `PYTHONPATH=tests python3 -m unittest tests/test_end_to_end.py tests/test_probe.py` | Real hooks, companion and simulator together |
| `python3 tests/test_home.py` | The Home Assistant provider against a stand-in server |
| `PYTHONPATH=tests python3 -m unittest tests/test_firmware.py` | The firmware on an emulated ESP32-S3 |

The Python tests need version 3.13 or later and `jsonschema`. Build the app first with `tools/build.sh`.
They use a temporary folder and never touch your settings, Keychain or running Deskbar.

The firmware test needs Espressif's emulator and an emulator build:

```bash
python3 $IDF_PATH/tools/idf_tools.py install qemu-xtensa
```

```bash
tools/firmware.py build qemu-s3
```

After changing how a screen looks, run `tools/golden.py --update` and review the pictures before committing.

## Long runs

`python3 tools/soak.py --hours 24` sends events, answers requests, drops the link, locks, and pauses the companion as if
the Mac slept. It stops at the first wrong answer or crash, and fails if memory keeps growing.

## Real services

These are skipped unless their setting is given to `swift test --package-path apps/mac --filter LiveTests`.

| Setting | Checks |
|---|---|
| `DESKBAR_LIVE_WEB=1` | Weather from Open-Meteo, for Greenwich |
| `DESKBAR_LIVE_REPO=/path/to/clone` | The latest GitHub Actions run, through `gh` |
| `DESKBAR_LIVE_HA_URL` and `DESKBAR_LIVE_HA_TOKEN` | A Home Assistant **test** server with the entities listed in `LiveTests.swift`. It switches them |

## Simulator controls

`--replay FILE`, `--clock HH:MM`, `--delay MS`, `--repeat`, `--drop SECONDS` and `--memory KB` imitate a fixed
recording, clock or fault. `--physical` shows the panel at its real size. In the window, **R** restarts and **D** disconnects.
With `--headless`, it reads commands such as `tap X Y`, `shot FILE`, `frames`, `memory` and `reset`.
