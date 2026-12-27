# Requirements and their status

Taken from the delivery plan of 26 December 2026. Status as of 27 December 2026.

- **Tested**: an automated test covers it
- **Built**: written, but not tried with the real service, account or device
- **Needs hardware** or **Needs you**: cannot be finished without a board, or your accounts or approval
- **Not built**

## Milestones

| | Requirement | Status |
|---|---|---|
| M0 | Record versions and capabilities, removable hooks with an exact diff | Tested in a separate project |
| M0 | Trace real Claude and Codex desktop sessions | **Needs you.** Hooks follow the vendors' documentation |
| M1 | Same interface code in simulator and firmware | Tested |
| M1 | 100, 75 and 50% views, physical-size view | Built. The window starts at the size that fits |
| M1 | Replay, fixed clock, delay, repeats, disconnect, reset, memory limit, frame timing | Tested, or used during development |
| M1 | Pictures of all 20 screens, long names, 10 sessions, no sessions | Tested |
| M2 | Menu bar app: sessions, pairing, layouts, diagnostics, updates, open at login | Built. Core parts tested |
| M2 | Sessions stay separate, stop is not success, history 24 hours by default | Tested |
| M2 | Lock hides everything and stops replies | Tested with a stand-in for the lock signal |
| M3 | Allow once, deny, questions, expiry, fallback to the Mac | Tested with recorded-format events |
| M3 | Races, replays, lost links, changed commands: at most one answer | Tested |
| M3 | Snooze | Built |
| Link | TLS with a key for each display, Bonjour or manual address, 16 KiB messages | Tested. Bonjour needs hardware |
| Link | USB pairing with a code on both screens, removal of a display | Tested on both sides, not over a real cable |
| Link | Retry after 1 to 30 seconds with variation, ask again after a gap | Tested |
| M4 | Firmware for the 8.8-inch bar and other panels | Builds. **Needs hardware** |
| M4 | Rotation, touch accuracy, brightness, Wi-Fi, current, temperature, 30 fps | **Needs hardware** |
| M5 | All 20 screens, and setup, pairing, update, recovery and lock states | Tested with sample data |
| M6 | Layout editor with templates, preview, reorder, undo, import and export | Built. Limits and revisions tested |
| M6 | Resize tiles | Widths of 1 to 3. No free dragging: tiles reflow to suit each panel |
| M6 | Brightness schedule, idle dimming, light theme, quiet hours | Built |
| M6 | Turn to a page for the active app, a call or a coming meeting | Tested. Off until chosen. Never interrupts a request or recent touch |
| M6 | Provider interface with a sample | Tested. [Guide](providers.md) |
| M7 | Automated checks on every pull request | Written. Linux jobs run locally in containers, never on GitHub |
| M7 | Signed updates, refusal of wrong files, rollback | Tested on the emulator |
| M7 | 50 reconnects, under 500 ms from event to display | Tested on one Mac, not over Wi-Fi |
| M7 | 24-hour run, sleep and wake cycles | `tools/soak.py` runs for any length and imitates sleep by pausing the companion. The [test report](test-report.md) gives the longest run. Real sleep not tried |
| M7 | Uninstaller that removes only Deskbar's changes | Tested on temporary files |
| M7 | Developer ID signing and notarisation | **Needs you.** Builds are signed for local use only |
| M7 | Case, wiring drawings, measured parts list | **Needs hardware.** [What is known](../hardware/README.md) |

## Screens

| Screen | Source of live data | Status |
|---|---|---|
| 01 Overview to 08 Reply, 10 Activity | Agent hooks | Tested |
| 09 Failed build | Agent test results; GitHub Actions through `gh` | Tested, including a live public repository |
| 11 Day, calendar | Apple Calendar, read only | Built |
| 12 Tasks | Tasks kept on the Mac. Added and edited there, ticked on either. Optional sync with one Apple Reminders list | Tested. The sync rules are tested, but not with Reminders itself |
| 13 Focus | Shared by display and Mac, survives a lost link | Tested |
| 14 Call | Zoom, through its English menus. Mute, camera and leave show only when their state can be read, and count as done only when it changes. No other calling app | Tested with a stand-in, **never with Zoom** |
| 15 Call task | Speech recognised on the Mac after a tap. Hears the Mac's microphone, not the other callers. Only a line you add is kept | Rules tested. **Never tried with real speech** |
| 16 Music | Apple Music or Spotify: artwork, play, pause, skip, open the player. No seek, queue or search | Built |
| 17 Home | Home Assistant entities you list. Open-Meteo weather | Tested with a stand-in for Home Assistant, and with live weather. No cameras |
| 18 Ambient, 19 Controls, 20 Offline | The display itself | Tested |

A live display never shows a control that does not work. Demo-only parts appear only with `--demo`, labelled DEMO.

## Added since the plan

| Requirement | How it is met |
|---|---|
| Any common ESP screen size, with a layout that adapts | 14 tested sizes, 16 boards, or any size and pixel density. See the [firmware guide](../targets/esp/README.md) |
| Panels that are too small are excluded | One shared rule stops the simulator and the firmware build |
| Project names come from the agent | Taken from the working folder or repository. None are in the source |

## Later scope

The plan places these after the desk release. None are built: the always-on Jarvis service, infrastructure
widgets, a phone view, presenter notes, haptics and a physical dial.
