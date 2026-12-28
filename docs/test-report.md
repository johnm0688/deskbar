# Test report, 27 December 2026

Version 1.0.0 before release, on an iMac (M1, macOS 27.2.1).

| Check | Result |
|---|---|
| Display logic | Pass |
| Mac companion | 39 of 39 pass |
| Hooks, companion and simulator together | 22 of 22 pass |
| Home Assistant provider against a stand-in server | Pass |
| Live weather, and builds from a public GitHub repository | Pass |
| Two-hour run: 71,948 events, 3,418 answers, 683 reconnects, 136 pauses, 113 locks | Pass. No wrong answers, memory steady |
| 24-hour runs before the tap fix | **Failed.** One stopped after 2 hours 36 minutes. Of four more, one stopped after nearly 10 hours and 17,123 answers, and the others were then ended early |
| Tap in the same frame as a redraw | **Known fault.** The tap is lost, so a screen can stay open after pressing Done. A forced repeat gave the same failure as the long run. A fix passes the tests but is not in `main` yet |
| 24-hour runs with the tap fix | Running |
| Layout on 14 panel sizes, and firmware boards that differ, within 2 MB of memory | Pass |
| Pictures of 20 screens on 5 panel shapes | Match on macOS and Ubuntu 24.04 |
| Firmware on an emulated ESP32-S3: pairing, approval, lost Mac, power loss, updates, rollback | 3 of 3 pass |
| Firmware builds | All 16 boards |
| Agent event to simulator, 95th percentile, same Mac | 40 to 58 ms across runs. The limit is 500 ms |
| Delay added to an agent by a hook, 95th percentile | 13 to 50 ms across runs |
| Interface memory on the 8.8-inch bar | 989 KB at most, without the frame buffer |

## Found and fixed

- The display redrew everything for each keep-alive message and could miss a tap while doing so.
- The emulator's picture driver sometimes crashed during updates, and its network card lost packets. Neither is in firmware for real boards.
- After a short Mac sleep that left the link open, the display stayed on "Mac offline".
- Deleting the Deskbar list in Reminders would have deleted the tasks on the Mac. Found by review.
- The interface crashed on Intel computers, because one line relied on the order a compiler happens to choose. Found by the checks on GitHub.
- A display that had just restarted lost the timer of an agent already at work. Also found by the checks on GitHub.
- "Tests passed" stayed visible after an agent edited files.

## Not tested

- Any physical display: touch, picture, Wi-Fi, Bonjour, USB pairing, speed, power and heat
- An approval or question from a real Claude Code or Codex session
- Real Calendar, Reminders, music and Zoom, speech from a real microphone, a real Home Assistant server, and builds from a private repository
- Pairing and updating from the Mac app's own window
- A full 24-hour run, and real sleep, wake and lock. Tests pause the companion to imitate sleep
- The GitHub release workflow. The checks workflow passes there

Do these before relying on Deskbar. For the first two, start with a throwaway repository.
