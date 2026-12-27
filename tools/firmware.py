#!/usr/bin/env python3
"""Build and install display firmware. Run after ESP-IDF's export.sh.

  tools/firmware.py list
  tools/firmware.py build <board>...
  tools/firmware.py flash <board> <serial port>
"""
import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ESP = ROOT / "targets/esp"


def boards():
    out = {}
    for path in sorted((ESP / "boards").glob("*.defaults")):
        text = path.read_text()
        out[path.stem] = {"name": text.splitlines()[0][2:], **dict(re.findall(r"^# (target|driver|size): (\S+)", text, re.M))}
    return out


def idf(board, about, *command):
    build = ROOT / "build/esp" / board
    # ESP-IDF adds sdkconfig.defaults.<chip> after the first of these, so the board's settings win.
    defaults = [ESP / "sdkconfig.defaults", ESP / "boards" / f"{board}.defaults"]
    subprocess.run(["idf.py", "-C", str(ESP), "-B", str(build), f"-DIDF_TARGET={about['target']}", f"-DSDKCONFIG={build}/sdkconfig",
                    f"-DSDKCONFIG_DEFAULTS={';'.join(map(str, defaults))}", f"-DDESKBAR_BOARD={board}", f"-DDESKBAR_DRIVER={about['driver']}",
                    f"-DDEPENDENCIES_LOCK={ESP}/locks/{about['driver']}.lock", *command], check=True)
    return build


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["list", "build", "flash"])
    parser.add_argument("names", nargs="*")
    args = parser.parse_args()
    known = boards()
    if args.command == "list":
        for name, about in known.items():
            print(f"{name:20} {about['target']:9} {about['size']:9} {about['name']}")
        return
    port = args.names.pop() if args.command == "flash" and len(args.names) == 2 else None
    if not args.names or (args.command == "flash" and not port) or any(n not in known for n in args.names):
        sys.exit("Unknown board or missing argument. Try: tools/firmware.py list")
    if not shutil.which("idf.py"):
        sys.exit("ESP-IDF is not active. Run: . ~/esp/esp-idf/export.sh")
    key = ESP / "signing_key.pem"
    if not key.exists():
        subprocess.run(["espsecure.py", "generate_signing_key", "--version", "2", "--scheme", "rsa3072", str(key)], check=True)
        key.chmod(0o600)
        print(f"Created {key}. Keep a private copy: displays only accept updates signed with it.")
    for name in args.names:
        config = ROOT / "build/esp" / name / "sdkconfig"
        if args.command == "build":
            config.unlink(missing_ok=True)  # Always from the tracked settings.
        build = idf(name, known[name], *(["-p", port, "flash"] if port else ["build"]))
        out = ROOT / "build/firmware"
        out.mkdir(parents=True, exist_ok=True)
        shutil.copy(build / f"deskbar-{name}.bin", out)
        print(f"{name}: {(out / f'deskbar-{name}.bin').stat().st_size // 1024} KB")


try:
    main()
except subprocess.CalledProcessError as error:
    sys.exit(error.returncode)
