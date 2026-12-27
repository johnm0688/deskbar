#!/usr/bin/env python3
"""Compare rendered screens with the approved pictures in docs/screens and tests/golden.

  tools/golden.py                 compare, and save any differences in build/golden
  tools/golden.py --update        approve the current pictures

Needs Pillow.
"""
import argparse
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageChops

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "build/deskbar-sim"
OUT = ROOT / "build/golden"
# The 20 planned screens on the main panel, and a sample on each other shape.
SETS = {"bar-8.8": (ROOT / "docs/screens", range(1, 21))}
for profile in ("wide-7", "square-4", "tall-5", "tall-bar"):
    SETS[profile] = (ROOT / "tests/golden" / profile, (1, 2, 3, 5, 9, 13, 21, 28))
ALLOWED = 0.004  # Share of pixels that may differ visibly: running timers, and rounding on other computers.


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--update", action="store_true")
    update = parser.parse_args().update
    OUT.mkdir(parents=True, exist_ok=True)
    bad = 0
    for profile, (folder, screens) in SETS.items():
        lines = "".join(f"screen {n}\nwait 400\nshot {OUT}/{profile}-{n:02d}.bmp\n" for n in screens)
        subprocess.run([SIM, "--demo", "--headless", "--clock", "14:12", "--profile", profile], input=lines, text=True, check=True,
                       stdout=subprocess.DEVNULL)
        for n in screens:
            shot = OUT / f"{profile}-{n:02d}.bmp"
            now, approved = Image.open(shot).convert("RGB"), folder / f"{n:02d}.png"
            if update:
                folder.mkdir(parents=True, exist_ok=True)
                now.save(approved, optimize=True)
                shot.unlink()
                continue
            before = Image.open(approved).convert("RGB")
            if before.size == now.size:
                difference = ImageChops.difference(before, now).convert("L").point(lambda v: 255 if v > 24 else 0)
                share = difference.histogram()[255] / (now.width * now.height)
            else:
                difference, share = now, 1
            if share > ALLOWED:
                bad += 1
                now.save(OUT / f"{profile}-{n:02d}-now.png")
                difference.save(OUT / f"{profile}-{n:02d}-difference.png")
                print(f"{profile} screen {n}: {share:.2%} of pixels changed")
            shot.unlink()
    print("Pictures updated" if update else f"{bad} pictures changed" if bad else "All pictures match")
    sys.exit(1 if bad else 0)


main()
