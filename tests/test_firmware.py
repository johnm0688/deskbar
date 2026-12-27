"""Runs the real firmware in an emulator against the real companion. Build both first: see tests/README.md."""
import base64
import hashlib
import json
import os
import re
import socket
import ssl
import struct
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from emulator import BUILD, Emulator

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "build/Deskbar.app/Contents"
KEY = bytes(range(32))
SHOTS = os.environ.get("DESKBAR_SHOTS")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Mac:
    """The Mac's end of the link, for tests the companion has no automatic control for."""

    def __init__(self, port, device):
        self.device, self.seq, self.data = device, 0, b""
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.maximum_version = ssl.TLSVersion.TLSv1_2
        context.set_ciphers("PSK-AES128-GCM-SHA256")
        context.set_psk_server_callback(lambda identity: KEY if identity == device else b"")
        with socket.create_server(("127.0.0.1", port)) as server:
            server.settimeout(60)
            raw, _ = server.accept()
        raw.settimeout(20)
        self.socket = context.wrap_socket(raw, server_side=True)
        self.socket.settimeout(30)
        while b"\r\n\r\n" not in self.data:
            self.data += self.socket.recv(4096)
        head, self.data = self.data.split(b"\r\n\r\n", 1)
        key = re.search(rb"Sec-WebSocket-Key: (\S+)", head, re.I)[1]
        accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        self.socket.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        self.socket.settimeout(1)
        self.hello = self.wait("hello")

    def send(self, kind, **fields):
        self.seq += 1
        body = json.dumps({"v": 1, "src": "mac", "dev": self.device, "id": str(self.seq), "seq": self.seq, "ts": 0, "type": kind, **fields}).encode()
        size = bytes([len(body)]) if len(body) < 126 else b"\x7e" + struct.pack(">H", len(body))
        self.socket.sendall(b"\x81" + size + body)

    def take(self, n):
        end = time.time() + 60
        while len(self.data) < n:
            try:
                part = self.socket.recv(65536)
            except TimeoutError:  # The real Mac also speaks at least this often.
                if time.time() > end:
                    raise
                self.send("ping")
                continue
            if not part:
                raise ConnectionError("closed")
            self.data += part
        out, self.data = self.data[:n], self.data[n:]
        return out

    def wait(self, kind, seconds=60):
        end = time.time() + seconds
        while time.time() < end:
            head = self.take(2)
            size = head[1] & 127
            if size == 126:
                size = struct.unpack(">H", self.take(2))[0]
            mask, body = self.take(4), self.take(size)
            if head[0] & 15 == 1:
                message = json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(body)))
                if message["type"] == kind:
                    return message
        raise TimeoutError(f"No {kind} message")

    def update(self, image, **changes):
        """Sends an update and returns the display's last answer."""
        self.send("ota_begin", **{"size": len(image), "sha256": hashlib.sha256(image).hexdigest(), "version": "test", "board": "qemu-s3", **changes})
        answer = self.wait("ota_ack")
        while answer["ok"] and not answer["done"]:
            at = answer["next"]
            if at < len(image):
                self.send("ota_chunk", offset=at, data=base64.b64encode(image[at:at + 8192]).decode())
            else:
                self.send("ota_end")
            answer = self.wait("ota_ack")
        return answer


class Firmware(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(temporary.cleanup)
        self.addCleanup(self.explain)
        self.dir = Path(temporary.name)
        self.port = free_port()
        self.boot()
        self.emulator.wait("storage ok")

    def boot(self):
        self.emulator = Emulator(self.dir)
        self.addCleanup(self.emulator.close)

    def explain(self):
        """Prints the display's own log when a test fails."""
        if any(error for _, error in getattr(self._outcome.result, "errors", []) + self._outcome.result.failures):
            print("Display log:\n" + self.emulator.log[-3000:].decode(errors="replace"))

    def shot(self, name):
        if SHOTS:
            self.emulator.screenshot(str(Path(SHOTS) / f"{name}.ppm"))

    def pair(self):
        """Plays the Mac's side of USB pairing. CompanionTests.swift covers the real one."""
        e, nonce = self.emulator, "a" * 32
        provision = {"t": "provision", "ssid": "test", "password": "secret-word", "host": "10.0.2.2", "port": self.port, "key": KEY.hex()}
        e.send("@DB " + json.dumps(provision))  # Too early: must be ignored.
        e.send("@DB " + json.dumps({"t": "hello", "nonce": nonce}))
        hello = json.loads(re.search(r"@DB (\{.*)", e.wait("@DB {"))[1])
        self.assertEqual((hello["t"], hello["board"], hello["width"], hello["height"]), ("hello", "qemu-s3", 800, 480))
        time.sleep(1.5)
        self.shot("pairing")
        e.tap(700, 420)
        self.assertIn('"agree"', e.wait("@DB {"))
        e.send("@DB " + json.dumps(provision))
        self.assertIn('"saved"', e.wait("@DB {"))
        log = e.wait("storage ok")  # It restarts by itself.
        self.assertNotIn("secret-word", log)
        return hello["id"]

    def test_link(self):
        """The same path as below against a stand-in for the Mac, so it also runs on Linux."""
        mac = Mac(self.port, self.pair())
        self.assertEqual(mac.hello["max_frame"], 16384)
        request = {"id": "r1", "kind": "approval", "title": "Run project tests?", "body": "npm test", "folder": "~/any-repo", "options": [],
                   "queued": 0, "expires_ms": 30000, "can_allow": True, "reason": ""}
        session = {"id": "s1", "provider": "claude", "project": "any-repo", "folder": "~/any-repo", "state": "awaiting_decision",
                   "activity": "Needs approval", "request": request}
        mac.send("time", epoch_ms=1784729520000, offset_s=3600)
        mac.send("snapshot", locked=False, total=1, sessions=[session], activity=[])
        for x, y in ((200, 150), (690, 440)):  # Open the request, then allow it.
            for _ in range(3):
                time.sleep(1)
                mac.send("ping")
            self.shot(f"link-{x}")
            self.emulator.tap(x, y)
        decision = mac.wait("decision")
        self.assertEqual((decision["request"], decision["choice"]), ("r1", "allow"))
        mac.seq += 1  # A lost message must make the display ask for everything again.
        mac.send("ping")
        mac.wait("resync")
        mac.send("nonsense" * 3000)  # An oversized message ends the connection, and the display returns.
        self.emulator.wait("net: Disconnected")
        Mac(self.port, mac.device)

    @unittest.skipUnless(APP.exists(), "needs the Mac app")
    def test_pair_approve_and_survive_power_loss(self):
        device = self.pair()
        home = self.dir / "mac"
        home.mkdir()
        (home / "policy.json").write_text(json.dumps({"/w/my-app": ["npm test"]}))
        (home / "config.json").write_text(json.dumps({"devices": [
            {"id": device, "name": "Emulator", "board": "qemu-s3", "width": 800, "height": 480, "dpi": 133, "port": self.port}]}))
        (home / f"test-secret-device-{device}").write_bytes(KEY)
        environment = {**os.environ, "DESKBAR_DIR": str(home)}

        def companion():
            process = subprocess.Popen([APP / "MacOS/Deskbar", "--headless"], env=environment, stderr=subprocess.DEVNULL)
            self.addCleanup(lambda: (process.kill(), process.wait()))
            return process

        def ask():
            hook = subprocess.Popen([APP / "Helpers/deskbar-hook", "claude"], env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            hook.stdin.write(json.dumps({"hook_event_name": "PermissionRequest", "session_id": "s", "cwd": "/w/my-app", "tool_name": "Bash",
                                         "tool_input": {"command": "npm test"}}).encode())
            hook.stdin.close()
            hook.stdin = None
            time.sleep(4)
            return hook

        mac = companion()
        self.emulator.wait("net: Connected")
        time.sleep(3)
        self.shot("connected")
        hook = ask()
        self.shot("request")
        self.emulator.tap(200, 150)  # Opens the request.
        time.sleep(1.5)
        self.shot("review")
        self.emulator.tap(690, 440)
        out, _ = hook.communicate(timeout=20)
        self.assertEqual(json.loads(out)["hookSpecificOutput"]["decision"]["behavior"], "allow")

        mac.kill()  # The Mac goes away and comes back.
        self.emulator.wait("net: Disconnected")
        time.sleep(1)
        self.shot("offline")
        companion()
        self.emulator.wait("net: Connected", 90)

        self.emulator.close()  # Power is cut. Pairing must survive.
        self.boot()
        self.emulator.wait("net: Connected", 90)

    def test_updates(self):
        device = self.pair()
        image = (BUILD / "deskbar-qemu-s3.bin").read_bytes()
        mac = Mac(self.port, device)
        self.assertEqual(mac.hello["firmware"], (ROOT / "VERSION").read_text().strip())
        refused = [
            (image, {"board": "waveshare-s3-7"}, "another display"),
            (image.replace(b"deskbar-qemu-s3\0", b"deskbar-qemu-s4\0", 1), {}, "another display"),
            (image, {"sha256": "0" * 64}, "intact"),
            (image, {"size": 40 << 20}, "fit"),
            (image[:700_000] + bytes([image[700_000] ^ 1]) + image[700_001:], {}, "signature"),
        ]
        for data, changes, reason in refused:
            answer = mac.update(data, **changes)
            self.assertFalse(answer["ok"])
            self.assertIn(reason, answer["reason"])
        self.assertTrue(mac.update(image)["done"])
        self.assertIn("0x400000", self.emulator.wait("Loaded app from partition"))
        self.emulator.wait("storage ok")
        self.emulator.close()  # It never finished starting, so the old version must return.
        self.boot()
        self.assertIn("0x20000", self.emulator.wait("Loaded app from partition"))
        self.assertTrue(Mac(self.port, device).update(image)["done"])
        self.assertIn("0x400000", self.emulator.wait("Loaded app from partition"))
        self.emulator.wait("New version kept")
        self.emulator.close()
        self.boot()
        self.assertIn("0x400000", self.emulator.wait("Loaded app from partition"))


if __name__ == "__main__":
    unittest.main()
