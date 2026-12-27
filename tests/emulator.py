"""Runs the qemu-s3 firmware in Espressif's emulator."""
import glob
import os
import re
import shutil
import socket
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build/esp/qemu-s3"


def find_qemu():
    found = shutil.which("qemu-system-xtensa")
    return found or next(iter(glob.glob(os.path.join(os.environ.get("IDF_TOOLS_PATH") or os.path.expanduser("~/.espressif"), "tools/qemu-xtensa/*/qemu/bin/qemu-system-xtensa"))), None)


class Emulator:
    """`folder` holds flash.bin, the emulated display's storage. It survives restarts."""

    def __init__(self, folder):
        self.folder, self.log, self.closed = Path(folder), b"", False
        self.flash = self.folder / "flash.bin"
        if not self.flash.exists():
            image = bytearray(b"\xff" * (8 << 20))
            for line in (BUILD / "flash_args").read_text().splitlines():
                if match := re.match(r"(0x[0-9a-f]+) (\S+)", line):
                    data = (BUILD / match[2]).read_bytes()
                    image[int(match[1], 16):int(match[1], 16) + len(data)] = data
            self.flash.write_bytes(image)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        self.process = subprocess.Popen(
            [find_qemu(), "-M", "esp32s3", "-m", "8M", "-display", "none", "-drive", f"file={self.flash},if=mtd,format=raw",
             "-nic", "user,model=open_eth", "-serial", f"tcp:127.0.0.1:{port},server", "-monitor", "stdio"],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=(self.folder / "qemu.log").open("wb"))
        for _ in range(100):  # The emulator waits for this connection, so no output is missed.
            try:
                self.serial = socket.create_connection(("127.0.0.1", port))
                break
            except ConnectionRefusedError:
                time.sleep(0.05)
        self.serial.settimeout(0.2)

    def wait(self, text, seconds=60):
        """Waits for new serial output containing `text`, and returns everything up to the end of that line."""
        text, end = text.encode(), time.time() + seconds
        while time.time() < end:
            at = self.log.find(text)
            if at >= 0 and (stop := self.log.find(b"\n", at)) >= 0:
                seen, self.log = self.log[:stop], self.log[stop + 1:]
                return seen.decode(errors="replace")
            try:
                part = self.serial.recv(65536)
                if not part:
                    break
                self.log += part
            except TimeoutError:
                pass
        raise TimeoutError(f"{text!r} not seen. Last output:\n{self.log[-3000:].decode(errors='replace')}")

    def send(self, line):
        for i in range(0, len(line) + 1, 64):  # A UART this fast has a small buffer.
            self.serial.sendall((line + "\n")[i:i + 64].encode())
            time.sleep(0.01)

    def tap(self, x, y):
        self.send(f"@TAP {x} {y}")
        time.sleep(0.8)

    def screenshot(self, path):
        for _ in range(3):  # Asking for a picture is what makes the emulated panel copy the next one.
            Path(path).unlink(missing_ok=True)
            self.send("@SHOT")
            self.process.stdin.write(f"screendump {path}\n".encode())
            self.process.stdin.flush()
            time.sleep(0.4)
        if not Path(path).exists():
            raise TimeoutError("no screenshot")

    def close(self):
        if self.closed:
            return
        self.closed = True
        if self.process.poll() is not None:
            print(f"The emulator stopped by itself ({self.process.returncode}): {(self.folder / 'qemu.log').read_text(errors='replace')[-2000:]}")
        self.serial.setblocking(False)
        try:  # Keep what it last said, for tests that failed.
            while part := self.serial.recv(65536):
                self.log += part
        except OSError:
            pass
        self.process.kill()
        self.process.wait()
        self.serial.close()
