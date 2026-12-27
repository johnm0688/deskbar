#!/usr/bin/python3
"""Read-only Claude Code hook observer for M0.

Records allowlisted metadata only. Never prints and always exits 0, so it
cannot make a permission decision. Prompts, commands, tool output, transcript
paths and full folder paths are not stored.
"""
import hashlib
import json
import os
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOG = Path(os.environ.get("DESKBAR_PROBE_LOG", ROOT / ".probe/events/claude.jsonl"))
MAX_BYTES = 4 * 1024 * 1024

SAFE = (
    "hook_event_name", "session_id", "turn_id", "prompt_id", "tool_use_id",
    "agent_id", "agent_type", "tool_name", "permission_mode", "source",
    "reason", "notification_type", "stop_hook_active", "is_interrupt",
    "duration_ms",
)


def digest(value):
    raw = json.dumps(value, sort_keys=True, ensure_ascii=False).encode()
    return hashlib.sha256(raw).hexdigest()[:16]


def record(payload):
    out = {"observed_at": time.time(), "monotonic": time.monotonic()}
    for key in SAFE:
        value = payload.get(key)
        if isinstance(value, (bool, int, float)):
            out[key] = value
        elif isinstance(value, str):
            out[key] = value[:200]
    # Names only: shows which fields this build supplies, without their values.
    out["payload_keys"] = sorted(payload)
    if isinstance(payload.get("cwd"), str):
        out["cwd_name"] = os.path.basename(payload["cwd"])
        out["cwd_hash"] = digest(payload["cwd"])
    if isinstance(payload.get("tool_input"), dict):
        out["tool_input_keys"] = sorted(payload["tool_input"])
        out["tool_input_hash"] = digest(payload["tool_input"])
    return out


def main():
    raw = sys.stdin.buffer.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        entry = {"observed_at": time.time(), "observer_error": "oversized"}
    else:
        entry = record(json.loads(raw))
    LOG.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    line = (json.dumps(entry) + "\n").encode()
    fd = os.open(str(LOG), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, line)
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass  # An observer failure must never affect the session.
    sys.exit(0)
