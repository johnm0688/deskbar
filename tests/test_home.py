"""The Home Assistant provider against a stand-in server that follows its documented WebSocket API."""
import base64
import hashlib
import json
import os
import re
import socket
import struct
import subprocess
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOKEN = "stand-in"


class Home:
    def __init__(self):
        self.calls = []
        self.states = {
            "input_boolean.lamp": ("off", {"friendly_name": "Desk lamp"}),
            "climate.office": ("heat", {"friendly_name": "Office", "temperature": 20, "current_temperature": 19, "min_temp": 7, "max_temp": 25, "target_temp_step": 0.5}),
            "sensor.printer": ("42", {"friendly_name": "Printer", "unit_of_measurement": "%"}),
            "lock.door": ("locked", {"friendly_name": "Door"}),
        }
        self.server = socket.create_server(("127.0.0.1", 0))
        self.port = self.server.getsockname()[1]
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            try:
                peer, _ = self.server.accept()
            except OSError:
                return
            threading.Thread(target=self.serve, args=(peer,), daemon=True).start()

    def state(self, entity):
        value, attributes = self.states[entity]
        return {"entity_id": entity, "state": value, "attributes": attributes}

    def serve(self, peer):
        stream = peer.makefile("rb")
        head = b""
        while not head.endswith(b"\r\n\r\n"):
            head += stream.readline()
        assert head.startswith(b"GET /api/websocket ")
        key = re.search(rb"Sec-WebSocket-Key: (\S+)", head, re.I)[1]
        accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        peer.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n")

        def send(message):
            body = json.dumps(message).encode()
            peer.sendall(b"\x81" + (bytes([len(body)]) if len(body) < 126 else b"\x7e" + struct.pack(">H", len(body))) + body)
        send({"type": "auth_required", "ha_version": "stand-in"})
        allowed = events = False
        while len(first := stream.read(2)) == 2:
            size = first[1] & 127
            if size == 126:
                size = struct.unpack(">H", stream.read(2))[0]
            mask, body = stream.read(4), stream.read(size)
            if first[0] & 15 != 1:
                break
            m = json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(body)))
            if m["type"] == "auth":
                allowed = m["access_token"] == TOKEN
                send({"type": "auth_ok" if allowed else "auth_invalid"})
                if not allowed:
                    break
                continue
            assert allowed
            result = {"id": m["id"], "type": "result", "success": True, "result": None}
            if m["type"] == "subscribe_events":
                events = m["id"]
            if m["type"] == "get_states":
                result["result"] = [self.state(e) for e in self.states]
            send(result)
            if m["type"] == "call_service":
                entity = m["target"]["entity_id"]
                self.calls.append((m["domain"], m["service"], entity))
                value, attributes = self.states[entity]
                if m["service"].startswith("turn_"):
                    value = m["service"][5:]
                self.states[entity] = (value, {**attributes, **m.get("service_data", {})})
                send({"id": events, "type": "event", "event": {"event_type": "state_changed", "data": {"entity_id": entity, "new_state": self.state(entity)}}})
        peer.close()


class HomeTest(unittest.TestCase):
    def test_provider(self):
        home = Home()
        self.addCleanup(home.server.close)
        environment = {**os.environ, "DESKBAR_LIVE_HA_URL": f"http://127.0.0.1:{home.port}", "DESKBAR_LIVE_HA_TOKEN": TOKEN}
        run = subprocess.run(["swift", "test", "--package-path", ROOT / "apps/mac", "--filter", "testHomeAssistant$"], env=environment, capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stdout[-3000:] + run.stderr[-3000:])
        self.assertIn("with 0 failures", run.stdout + run.stderr)
        self.assertEqual(home.calls, [("input_boolean", "turn_on", "input_boolean.lamp"), ("climate", "set_temperature", "climate.office")])


if __name__ == "__main__":
    unittest.main()
