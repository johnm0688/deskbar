# Deskbar

A desk touchscreen for coding agents. See which session needs you, approve or answer it with a tap,
and keep your calendar, tasks, music, builds and home controls in view.

![All 20 screens](docs/screens/overview.png)

```
Claude Code or Codex hook → deskbar-hook → Deskbar for Mac → display (ESP32 over Wi-Fi, or the simulator)
```

Project names, folders and branches always come from the agent that is working. The pictures use sample data.

> Tested in the simulator and on an emulated ESP32-S3. **It has not run on a physical display yet,
> or answered a real Claude or Codex request.** See the [test report](docs/test-report.md).

## Try it

```bash
tools/bootstrap.sh
```

```bash
tools/build.sh
```

```bash
open build/Deskbar.app
```

Deskbar lives in the menu bar. In **Settings › Displays**, pick a panel size and choose **Open** for
your own dashboard or **Open demo** for all 20 screens. In **Settings › Agents**, connect Claude Code
or Codex: you see the exact change to your settings before it is written.

## Screen sizes

One interface adapts to every panel: bars, landscape, square and upright. Text and touch targets
keep their physical size. List the tested sizes, or try any other:

```bash
build/deskbar-sim --list
```

```bash
build/deskbar-sim --demo --size 1024x600 --dpi 170
```

Panels need at least 400 pixels and 52 mm on the short side, and 70 mm on the long side. Smaller
ones cannot fit safe touch targets, so the simulator refuses them and their firmware does not build.

## Guides

- [Set up a display](docs/setup.md), [recover one](docs/recovery.md)
- [Hardware and parts](hardware/README.md), [firmware and new boards](targets/esp/README.md)
- [Write a widget provider](docs/providers.md)
- [Requirements and their status](docs/requirements.md), [capability matrix](docs/capability-matrix.md),
  [compatibility](docs/compatibility.md), [test report](docs/test-report.md), [running the tests](tests/README.md)

## Safety rules

- **Allow once** works only for an exact command you listed for that exact folder. Compound commands,
  `sudo` and unusual characters always go to the Mac. Deny is always available.
- With no display connected nothing waits. Otherwise a request returns to the Mac after 45 seconds,
  or at once if the display, the companion or the Mac's unlocked state goes away.
- Displays pair over USB with a code on both screens. Each has its own key, kept in the Keychain.
- Activity stays in memory. Commands and prompts are never written to disk or to diagnostics.
