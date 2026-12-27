# Compatibility

| Part | Version |
|---|---|
| Deskbar for Mac | 1.0.0, macOS 14 or later |
| Display firmware | 1.0.0, protocol 1 |
| Claude Code hooks | Checked with 2.1.358 |
| Codex hooks | Written from its documentation, never run |
| ESP-IDF | 5.5.7 |
| LVGL | 9.6.1 |

The Mac and display refuse to talk if their protocol numbers differ. Within protocol 1, either side can be
updated first. Update the Mac first when a release says the protocol changed.
