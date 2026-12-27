# Desktop capability matrix

Recorded 27 December 2026. **Observed** means seen on this Mac. **Documented**
means the vendor describes it but it has not been tested here.

## Environment

| Item | Value |
|---|---|
| Mac | iMac21,1, Apple M1, 16 GB |
| macOS | 27.2.1 (26B131) |
| Claude desktop | 20.3155.1 |
| Claude Code bundled with desktop | 2.1.358 |
| Codex desktop | Not found |
| Existing Claude user hooks | None |
| Managed Claude settings file | None found |

The delivery plan names an M3 MacBook Air. These results apply only to the iMac above.

## Capabilities

| Capability | Claude Code desktop | Codex desktop |
|---|---|---|
| Local hooks run | Observed in bundled CLI 2.1.358, desktop untested | Untested |
| Session start, prompt and session end events | Observed in bundled CLI, desktop untested | Documented, desktop untested |
| Tool, stop and notification events | Documented, untested | Documented, desktop untested |
| Permission request event | Documented, untested | Documented, desktop untested |
| Allow or deny from a hook | Documented, untested | Documented, desktop untested |
| Mac prompt usable while a hook waits | Untested | Untested |
| Safe fallback after hook timeout | Untested | Untested |
| Answer a structured question | Documented, untested | No documented method found |
| Open an exact session | CLI method documented, untested | No documented method found |
| Live test progress | No source found | No source found |

## Notes

- The bundled CLI loaded the hooks in the disposable project, then stopped because it is not
  signed in. No model turn ran, so approvals and questions are not yet proven with real Claude.
- Allow, deny, question, timeout and disconnect paths pass using the documented hook formats
  and synthetic events. See the [test report](test-report.md).
