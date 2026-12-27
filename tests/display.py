"""A minimal display for tests: TLS with a pre-shared key, then WebSocket. Needs Python 3.13+."""
import base64
import json
import os
import socket
import ssl
import struct
import time


class Display:
    def __init__(self, port, device, key, claim=None):
        self.device, self.seq, self.seen, self.data = claim or device, 0, [], b""
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE  # The shared key authenticates both sides.
        context.maximum_version = ssl.TLSVersion.TLSv1_2
        context.set_ciphers("PSK-AES128-GCM-SHA256")
        context.set_psk_client_callback(lambda hint: (device, key))
        self.socket = context.wrap_socket(socket.create_connection(("127.0.0.1", port), 3))
        nonce = base64.b64encode(os.urandom(16)).decode()
        self.socket.sendall((f"GET / HTTP/1.1\r\nHost: deskbar\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                             f"Sec-WebSocket-Key: {nonce}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        while b"\r\n\r\n" not in self.data:
            self._read()
        head, self.data = self.data.split(b"\r\n\r\n", 1)
        assert b" 101 " in head, head

    def _read(self):
        part = self.socket.recv(65536)
        if not part:
            raise ConnectionError("closed")
        self.data += part

    def send(self, kind, **fields):
        self.seq += 1
        body = json.dumps({"v": 1, "src": "display", "dev": self.device, "id": f"{self.device}-{self.seq}", "seq": self.seq,
                           "ts": int(time.time() * 1000), "type": kind, **fields}).encode()
        mask = os.urandom(4)
        size = bytes([0x80 | len(body)]) if len(body) < 126 else b"\xfe" + struct.pack(">H", len(body))
        self.socket.sendall(b"\x81" + size + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(body)))

    def hello(self):
        self.send("hello", name="Test", board="test", firmware="0", width=1920, height=480, dpi=225, max_frame=16384,
                  layout_revision=0, kinds=["metric"])
        return self.wait("snapshot")

    def receive(self, seconds=5):
        self.socket.settimeout(seconds)
        while True:
            if len(self.data) >= 2:
                size, start = self.data[1] & 127, 2
                if size == 126 and len(self.data) >= 4:
                    size, start = struct.unpack(">H", self.data[2:4])[0], 4
                if (self.data[1] & 127) != 126 or start == 4:
                    if len(self.data) >= start + size:
                        kind, body = self.data[0] & 15, self.data[start:start + size]
                        self.data = self.data[start + size:]
                        if kind == 8:
                            raise ConnectionError("closed")
                        if kind in (1, 2):
                            message = json.loads(body)
                            self.seen.append(message)
                            return message
                        continue
            self._read()

    def wait(self, kind, check=lambda m: True, seconds=5):
        end = time.time() + seconds
        while time.time() < end:
            message = self.receive(max(0.05, end - time.time()))
            if message["type"] == kind and check(message):
                return message
        raise TimeoutError(kind)

    def close(self):
        self.socket.close()
