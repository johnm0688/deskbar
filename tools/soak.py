#!/usr/bin/env python3
"""Runs hooks, the companion and a paired display together for a long time.

  PYTHONPATH=tests tools/soak.py --hours 24

Uses a temporary folder. Fails on a crash, a wrong or repeated answer, or memory that keeps growing."""
import argparse
import json
import os
import random
import signal
import subprocess
import tempfile
import time
from pathlib import Path

APP = Path(__file__).resolve().parent.parent / "build/Deskbar.app/Contents"


def rss(pid):
    return int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout or 0) // 1024


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--hours", type=float, default=24)
    args = parser.parse_args()
    count = dict(events=0, allowed=0, denied=0, returned=0, reconnects=0, pauses=0, locks=0)
    with tempfile.TemporaryDirectory(dir="/tmp") as folder:
        home = Path(folder)
        (home / "policy.json").write_text(json.dumps({"/w/app": ["npm test"]}))
        env = {**os.environ, "DESKBAR_DIR": folder}
        mac = subprocess.Popen([APP / "MacOS/Deskbar", "--headless"], env=env)
        while not (home / "display.sock").exists():
            time.sleep(0.05)
        sim = subprocess.Popen([APP / "Helpers/deskbar-sim", "--headless"], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

        def do(*commands):
            for command in commands:
                sim.stdin.write(command + "\n")
                sim.stdin.flush()
                line = sim.stdout.readline().strip()
                assert line == "ok " + command, f"{line!r} instead of {command!r}"

        def hook(name, session, **fields):
            p = subprocess.Popen([APP / "Helpers/deskbar-hook", "claude"], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            p.stdin.write(json.dumps({"hook_event_name": name, "session_id": session, "cwd": "/w/app", **fields}))
            p.stdin.close()
            count["events"] += 1
            return p

        def answer(p):
            assert p.wait(60) == 0
            text = p.stdout.read()
            p.stdout.close()
            return json.loads(text)["hookSpecificOutput"]["decision"]["behavior"] if text else None

        do("waitfor No active sessions")
        end, step, memory, report = time.time() + args.hours * 3600, 0, [], 0
        try:
            while time.time() < end:
                step += 1
                for n in range(20):
                    assert answer(hook(random.choice(["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]), f"s{n % 10}", tool_name="Read", tool_input={})) is None
                want = random.choice(["Allow once", "Deny"])
                request = hook("PermissionRequest", "s1", tool_name="Bash", tool_input={"command": "npm test"})
                do("press Review request", "waitfor Allow once", "wait 450", "press " + want, "waitfor Decision sent")
                got = answer(request)
                assert got == want.split()[0].lower(), f"{want} became {got}"
                count["allowed" if got == "allow" else "denied"] += 1
                do("press Done", "wait 100")
                if step % 5 == 0:
                    do("drop", "wait 700")
                    count["reconnects"] += 1
                if step % 20 == 0:  # The display goes away with a request open.
                    request = hook("PermissionRequest", "s2", tool_name="Bash", tool_input={"command": "npm test"})
                    do("waitfor Review request", "drop")
                    assert answer(request) is None
                    count["returned"] += 1
                    do("wait 1500")
                if step % 25 == 0:
                    mac.send_signal(signal.SIGSTOP)
                    do("wait 4000", "waitfor Mac offline")
                    mac.send_signal(signal.SIGCONT)
                    do("wait 1500")
                    count["pauses"] += 1
                if step % 30 == 0:
                    for _ in range(2):
                        mac.send_signal(signal.SIGUSR1)
                        do("wait 500")
                    count["locks"] += 1
                assert mac.poll() is None and sim.poll() is None, "something crashed"
                if time.time() - report > 60:
                    report = time.time()
                    memory.append((rss(mac.pid), rss(sim.pid)))
                    print(time.strftime("%H:%M"), count, "MB: companion %d, display %d" % memory[-1], flush=True)
            if len(memory) > 20:  # Compare the settled middle with the end.
                middle, last = memory[len(memory) // 3: len(memory) // 2], memory[-len(memory) // 6:]
                for i, name in enumerate(("companion", "display")):
                    a, b = (sum(m[i] for m in part) / len(part) for part in (middle, last))
                    print(f"{name}: {a:.0f} MB then {b:.0f} MB")
                    assert b < a * 1.15 + 5, f"{name} memory keeps growing"
            print("Passed", count)
        finally:
            mac.send_signal(signal.SIGCONT)
            for p in (mac, sim):
                p.kill()
                p.wait()


if __name__ == "__main__":
    main()
