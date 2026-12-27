#!/usr/bin/env python3
"""Render every screen on every panel profile and reject layout faults.

Includes every firmware board. With --shots DIR it also saves images. Extra panels: --size 1280x400@160
"""
import argparse
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "build/deskbar-sim"
SCREENS = 33
LONGEST = 28  # The longest approvable command. A panel that cannot show it is not supported.


def run(name, args, shots):
    failures, output = [], []
    # A failed check ends the run, so resume from the next screen.
    start = 1
    while start <= SCREENS:
        lines = "".join(f"screen {n}\n" + (f"shot {shots}/{name}-{n:02d}.bmp\n" if shots else "") + "check\n" + ("waitfor ~/Dev/my-app\n" if n == LONGEST else "") for n in range(start, SCREENS + 1))
        done = subprocess.run([SIM, "--demo", "--headless", "--memory", "2048", "--clock", "14:12", *args], input=lines, capture_output=True, text=True)
        output = done.stdout.splitlines()
        shown = [int(l.split()[2]) for l in output if l.startswith("ok screen")]
        if done.returncode == 0:
            break
        last = shown[-1] if shown else start
        detail = [l for l in output if l.startswith("  ")]
        failures.append(f"{name} screen {last}:\n" + "\n".join(detail or [f"  exit {done.returncode} {done.stderr[-300:]}"]))
        start = last + 1
    return name, failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shots")
    parser.add_argument("--profile", action="append")
    parser.add_argument("--size", action="append", default=[])
    options = parser.parse_args()
    if options.shots:
        Path(options.shots).mkdir(parents=True, exist_ok=True)
    listed = subprocess.run([SIM, "--list"], capture_output=True, text=True, check=True).stdout
    jobs = [(p, ["--profile", p]) for p in (l.split("\t")[0] for l in listed.splitlines()) if not options.profile or p in options.profile]
    known = {tuple(l.split("\t")[1:3]) for l in listed.splitlines()}
    if not options.profile:
        for board in sorted((ROOT / "targets/esp/boards").glob("*.defaults")):
            text = board.read_text()
            pixels, dpi = re.search(r"^# size: (\S+)", text, re.M)[1], re.search(r"^CONFIG_DESKBAR_DPI=(\d+)", text, re.M)[1]
            if (pixels, f"{dpi} dpi") not in known:
                jobs.append((board.stem, ["--size", pixels, "--dpi", dpi]))
    for size in options.size:
        pixels, dpi = size.split("@")
        jobs.append((size, ["--size", pixels, "--dpi", dpi]))
    bad = 0
    with ThreadPoolExecutor(os.cpu_count()) as pool:
        for name, failures in pool.map(lambda j: run(j[0], j[1], options.shots), jobs):
            print(f"{name}: {'ok' if not failures else str(len(failures)) + ' screens with faults'}")
            for f in failures:
                print(f)
            bad += len(failures)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
