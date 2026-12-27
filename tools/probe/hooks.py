#!/usr/bin/python3
"""Preview, install or remove Deskbar hooks in ONE Claude settings file.

    hooks.py install   --settings PATH           # prints the diff only
    hooks.py install   --settings PATH --apply   # backs up, then writes
    hooks.py uninstall --settings PATH [--apply]

--hook observer (default) logs metadata. --hook deskbar connects the display.
"""
import argparse
import copy
import difflib
import json
import os
import shlex
import shutil
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve()
COMMANDS = {
    "observer": "/usr/bin/python3 " + shlex.quote(str(HERE.with_name("observe.py"))),
    "deskbar": shlex.quote(str(HERE.parents[2] / "build/Deskbar.app/Contents/Helpers/deskbar-hook")) + " claude",
}
COMMAND = COMMANDS["observer"]
EVENTS = (
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
    "PermissionDenied", "PostToolUse", "PostToolUseFailure", "Notification",
    "Interrupt", "SubagentStart", "SubagentStop", "Stop", "StopFailure",
    "SessionEnd",
)


def ours(handler):
    return isinstance(handler, dict) and handler.get("command") == COMMAND


def remove(settings):
    result = copy.deepcopy(settings)
    hooks = result.get("hooks")
    if not hooks:
        return result
    changed = False
    for event in list(hooks):
        kept = []
        for group in hooks[event]:
            handlers = group.get("hooks", [])
            others = [h for h in handlers if not ours(h)]
            if len(others) == len(handlers):
                kept.append(group)
                continue
            changed = True
            if others:
                kept.append({**group, "hooks": others})
        if kept or not hooks[event]:
            hooks[event] = kept
        else:
            del hooks[event]
    if changed and not hooks:
        del result["hooks"]
    return result


def install(settings):
    result = remove(settings)  # Makes repeated installs safe.
    hooks = result.setdefault("hooks", {})
    for event in EVENTS:
        # Deskbar holds approvals and questions for 45 s, then returns them to the Mac.
        waits = COMMAND == COMMANDS["deskbar"] and event in ("PermissionRequest", "PreToolUse")
        hooks.setdefault(event, []).append(
            {"hooks": [{"type": "command", "command": COMMAND, "timeout": 60 if waits else 5}]}
        )
    return result


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = 0o600
    if path.exists():
        mode = path.stat().st_mode & 0o777
        backup = path.with_name(f"{path.name}.deskbar-{time.time_ns()}.bak")
        shutil.copy2(path, backup)
        print(f"Backup: {backup}")
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    with os.fdopen(fd, "w") as handle:
        handle.write(text)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "uninstall"))
    parser.add_argument("--settings", required=True, type=Path)
    parser.add_argument("--hook", choices=COMMANDS, default="observer")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    global COMMAND
    COMMAND = COMMANDS[args.hook]
    path = args.settings.expanduser().resolve()
    before = path.read_text() if path.exists() else ""
    try:
        current = json.loads(before) if before.strip() else {}
        after = (install if args.action == "install" else remove)(current)
    except (ValueError, AttributeError, TypeError) as error:
        sys.exit(f"Refusing to change {path}: unexpected settings ({type(error).__name__})")
    if after == current:
        print("No change needed.")
        return
    text = json.dumps(after, indent=2, ensure_ascii=False) + "\n"
    sys.stdout.writelines(difflib.unified_diff(
        before.splitlines(True), text.splitlines(True), str(path), "proposed"))
    if args.apply:
        write(path, text)
        print("Applied.")
    else:
        print("\nPreview only. Nothing was written.")


if __name__ == "__main__":
    main()
