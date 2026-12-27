"""Runs the real companion, hook helper and display together in a private folder."""
import json
import os
import socket
import ssl
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

import jsonschema

from display import Display

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/Deskbar.app/Contents"
SCHEMA = json.loads((ROOT / "protocol/v1.schema.json").read_text())
KEY = bytes(range(32))


def check(messages, side):
    schema = {**SCHEMA, "oneOf": [{"$ref": f"#/$defs/from_{side}"}]}
    for message in messages:
        kinds = [k for k in SCHEMA["$defs"][f"from_{side}"]["oneOf"] if k["properties"]["type"]["const"] == message.get("type")]
        assert kinds, f"unknown message {message.get('type')}"
        jsonschema.validate(message, {**kinds[0], "$defs": schema["$defs"]})


class EndToEnd(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir="/tmp")  # Socket paths must be short.
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "policy.json").write_text(json.dumps({"/w/my-app": ["npm test"]}))
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        (self.dir / "config.json").write_text(json.dumps({"devices": [
            {"id": "deskbar-test", "name": "Test", "board": "test", "width": 1920, "height": 480, "dpi": 225, "port": self.port}]}))
        (self.dir / "test-secret-device-deskbar-test").write_bytes(KEY)
        (self.dir / "tasks.json").write_text(json.dumps([{"id": "t1", "text": "Write notes"}]))
        self.env = {**os.environ, "DESKBAR_DIR": tmp.name}
        self.companion = self.start([APP / "MacOS/Deskbar", "--headless"])
        self.until(lambda: (self.dir / "display.sock").exists())

    def start(self, command, **options):
        process = subprocess.Popen(command, env=self.env, text=True, **options)
        def stop():
            if process.poll() is None:
                process.kill()
            process.wait()
            for stream in (process.stdin, process.stdout):
                if stream:
                    stream.close()
        self.addCleanup(stop)
        return process

    def until(self, check, seconds=5):
        end = time.time() + seconds
        while not check():
            self.assertLess(time.time(), end, "timed out")
            time.sleep(0.02)

    def display(self):
        process = self.start([APP / "Helpers/deskbar-sim", "--headless"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.do(process, "waitfor No active sessions")
        return process

    def do(self, display, *commands):
        for command in commands:
            display.stdin.write(command + "\n")
            display.stdin.flush()
            line = display.stdout.readline().strip()
            self.assertEqual(line, "ok " + command)

    def hook(self, name, session="s1", folder="/w/my-app", **fields):
        process = self.start([APP / "Helpers/deskbar-hook"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        process.stdin.write(json.dumps({"hook_event_name": name, "session_id": session, "cwd": folder, **fields}))
        process.stdin.close()
        return process

    def result(self, process, seconds=5):
        self.assertEqual(process.wait(seconds), 0)
        text = process.stdout.read()
        return json.loads(text)["hookSpecificOutput"] if text else None

    def ask(self, command="npm test", **extra):
        return self.hook("PermissionRequest", tool_name="Bash", tool_input={"command": command}, **extra)

    def test_allow_from_display(self):
        display = self.display()
        request = self.ask()
        self.do(display, "press Review request", "waitfor Allow once", "wait 450", "press Allow once", "waitfor Decision sent")
        self.assertEqual(self.result(request), {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}})

    def test_deny_from_display(self):
        display = self.display()
        request = self.ask()
        self.do(display, "press Review request", "waitfor Deny", "wait 450", "press Deny", "waitfor Decision sent")
        self.assertEqual(self.result(request)["decision"]["behavior"], "deny")

    def test_unlisted_command_cannot_be_allowed(self):
        display = self.display()
        request = self.ask("rm -rf build")
        self.do(display, "press Review request", "waitfor Not on your approved list", "wait 450", "press Allow once", "wait 200")
        self.assertIsNone(request.poll())
        self.do(display, "press Deny")
        self.assertEqual(self.result(request)["decision"]["behavior"], "deny")

    def test_question(self):
        display = self.display()
        questions = [{"question": "Which tests?", "header": "Tests", "multiSelect": False,
                      "options": [{"label": "Unit only"}, {"label": "Full suite"}]}]
        request = self.hook("PreToolUse", tool_name="AskUserQuestion", tool_input={"questions": questions})
        self.do(display, "press Answer question", "waitfor Full suite", "wait 450", "press Full suite", "waitfor Decision sent")
        out = self.result(request)
        self.assertEqual(out["updatedInput"], {"questions": questions, "answers": {"Which tests?": "Full suite"}})

    def test_nothing_waits_without_a_display(self):
        start = time.time()
        self.assertIsNone(self.result(self.ask()))
        self.assertLess(time.time() - start, 1)

    def test_display_loss_returns_request_to_mac(self):
        display = self.display()
        request = self.ask()
        self.do(display, "waitfor Review request")
        display.send_signal(signal.SIGKILL)
        self.assertIsNone(self.result(request))

    def test_companion_loss_returns_request_to_mac(self):
        display = self.display()
        request = self.ask()
        self.do(display, "waitfor Review request")
        self.companion.kill()
        self.assertIsNone(self.result(request))
        self.do(display, "waitfor Mac offline")
        self.assertIsNone(self.result(self.ask()))  # Companion absent.

    def test_two_sessions_with_the_same_folder_name(self):
        display = self.display()
        first = self.ask(session="a")
        self.do(display, "waitfor Review request")
        second = self.ask(session="b", folder="/other/my-app")
        self.do(display, "wait 200", "press Review request", "waitfor Allow once", "wait 450", "press Deny", "waitfor Decision sent")
        self.assertEqual(self.result(first)["decision"]["behavior"], "deny")
        self.assertIsNone(second.poll())

    def network(self, **options):
        for _ in range(40):
            try:
                display = Display(self.port, "deskbar-test", options.get("key", KEY), options.get("claim"))
                break
            except ConnectionRefusedError:
                time.sleep(0.05)
        self.addCleanup(display.close)
        return display

    def test_paired_display_over_tls(self):
        display = self.network()
        display.hello()
        request = self.ask()
        waiting = lambda m: m["sessions"] and m["sessions"][0].get("request")
        snapshot = display.wait("snapshot", waiting)
        self.assertEqual(snapshot["sessions"][0]["project"], "my-app")
        found = snapshot["sessions"][0]["request"]
        self.assertTrue(found["can_allow"])
        display.send("decision", request=found["id"], choice="allow")
        self.assertTrue(display.wait("receipt")["accepted"])
        self.assertEqual(self.result(request)["decision"], {"behavior": "allow"})
        display.send("decision", request=found["id"], choice="deny")
        self.assertFalse(display.wait("receipt")["accepted"])
        display.send("action", ref=1, widget="tasks", action="toggle_item", item="t1")
        self.assertEqual(display.wait("widget", lambda m: m["widget"] == "tasks")["value"], "1 of 1")
        self.assertTrue(display.wait("result")["ok"])
        check(display.seen, "mac")

    def test_wrong_key_or_identity_is_refused(self):
        self.network().hello()
        for options in ({"key": bytes(32)}, {"claim": "another"}):
            with self.assertRaises((ssl.SSLError, ConnectionError, TimeoutError)):
                self.network(**options).hello()
        with socket.create_connection(("127.0.0.1", self.port), 3) as plain:  # No encryption.
            plain.sendall(b"GET / HTTP/1.1\r\nUpgrade: websocket\r\n\r\n")
            plain.settimeout(6)
            try:
                self.assertNotIn(b"101", plain.recv(100))
            except ConnectionError:
                pass

    def test_silent_display_is_dropped(self):
        display = self.network()
        display.hello()
        request = self.ask()  # The display never answers, as if its Wi-Fi vanished.
        self.assertIsNone(self.result(request, 9))

    def test_fifty_reconnects_and_event_latency(self):
        for _ in range(50):
            display = self.network()
            display.hello()
            display.close()
        display = self.network()
        display.hello()
        times = []
        for n in range(100):
            if n % 20 == 0:
                display.send("status", free_memory=1, network="")
            start = time.time()
            process = self.hook("UserPromptSubmit" if n % 2 else "Stop", folder=f"/w/p{n}")
            display.wait("snapshot", lambda m: any(s["project"] == f"p{n}" for s in m["sessions"]))
            times.append(time.time() - start)
            process.wait()
        p95 = sorted(times)[94]
        print(f"\nevent to display p95 {p95 * 1000:.0f} ms (loopback)")
        self.assertLess(p95, 0.5)

    def test_lock_hides_the_display(self):
        display = self.display()
        request = self.ask()
        self.do(display, "waitfor Review request")
        self.companion.send_signal(signal.SIGUSR1)
        self.assertIsNone(self.result(request))
        self.do(display, "waitfor Mac locked")
        self.companion.send_signal(signal.SIGUSR1)
        self.do(display, "waitfor my-app")

    def test_simulator_messages_match_the_schema(self):
        self.companion.kill()
        self.companion.wait()
        path = self.dir / "display.sock"
        path.unlink()
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(path))
        server.listen()
        process = self.start([APP / "Helpers/deskbar-sim", "--headless"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        peer, _ = server.accept()
        self.addCleanup(peer.close)
        layout = {"v": 1, "type": "layout", "revision": 3, "pages": [{"name": "A", "tiles": [{"widget": "lamp"}, {"widget": "focus"}]}]}
        lamp = {"v": 1, "type": "widget", "widget": "lamp", "kind": "toggle", "title": "Lamp", "value": "On", "status": "live",
                "actions": [{"id": "toggle", "label": "Off"}]}
        for message in (layout, lamp, {"v": 1, "type": "snapshot", "sessions": []}):
            peer.sendall(json.dumps(message).encode() + b"\n")
        self.do(process, "waitfor Lamp", "press Lamp", "press Focus", "waitfor Start", "press Start", "wait 200")
        peer.settimeout(0.5)
        data = b""
        try:
            while part := peer.recv(65536):
                data += part
        except TimeoutError:
            pass
        messages = [json.loads(line) for line in data.splitlines()]
        check(messages, "display")
        self.assertLessEqual({"hello", "layout_ack", "action", "focus", "status"}, {m["type"] for m in messages})
        self.assertEqual([m["seq"] for m in messages], list(range(1, len(messages) + 1)))

    def test_mac_turns_the_page(self):
        self.companion.kill()
        self.companion.wait()
        path = self.dir / "display.sock"
        path.unlink()
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(path))
        server.listen()
        display = self.start([APP / "Helpers/deskbar-sim", "--headless"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        peer, _ = server.accept()
        self.addCleanup(peer.close)

        def send(what, **fields):
            peer.sendall(json.dumps({"v": 1, "type": what, **fields}).encode() + b"\n")

        def widget(name, title):
            send("widget", widget=name, kind="event", title=title, value=title + " value", status="live", actions=[{"id": "mute", "label": "Mute"}])
        send("layout", revision=3, pages=[{"name": "A", "tiles": [{"widget": "sessions"}]}, {"name": "B", "tiles": [{"widget": "calendar"}]}])
        widget("calendar", "Planning")
        widget("call", "Zoom")
        send("snapshot", sessions=[])
        self.do(display, "waitfor No active sessions")
        send("show", widget="calendar")
        self.do(display, "waitfor Planning value")
        send("show", widget="call")  # Not on any page, so it opens by itself.
        self.do(display, "waitfor Zoom value")
        send("show", widget="")
        self.do(display, "waitfor No active sessions")
        self.do(display, "swipe left", "waitfor Planning value")
        send("show", widget="call")  # Someone is using it, so it stays.
        self.do(display, "wait 300", "waitfor Planning value")

    def test_mac_pauses_during_a_request(self):
        """A stopped process looks to the display like a Mac that slept with the link still open."""
        display = self.display()
        request = self.ask()
        self.do(display, "press Review request", "waitfor Allow once")
        self.companion.send_signal(signal.SIGSTOP)
        self.do(display, "wait 4000", "waitfor Mac offline")
        self.companion.send_signal(signal.SIGCONT)
        self.do(display, "waitfor Allow once", "wait 450")  # Everything was sent again, and it has not expired.
        self.assertIsNone(request.poll())
        self.do(display, "press Deny", "waitfor Decision sent")
        self.assertEqual(self.result(request)["decision"]["behavior"], "deny")

    def test_replay_and_link_faults(self):
        path = ROOT / "fixtures/protocol/working-session.jsonl"
        check([json.loads(line) for line in path.read_text().splitlines()], "mac")
        replay = self.start([APP / "Helpers/deskbar-sim", "--headless", "--replay", path], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.do(replay, "waitfor any-repo", "waitfor Passed", "wait 4000", "waitfor any-repo")
        faulty = self.start([APP / "Helpers/deskbar-sim", "--headless", "--delay", "150", "--repeat", "--drop", "3"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.do(faulty, "waitfor No active sessions")
        self.hook("UserPromptSubmit").wait()
        self.do(faulty, "waitfor my-app", "wait 4000", "waitfor my-app", "drop", "waitfor Mac offline", "waitfor my-app")

    def test_overhead_and_burst(self):
        self.display()
        times = []
        for n in range(100):
            start = time.time()
            self.assertIsNone(self.result(self.hook("PreToolUse", session=f"s{n % 10}", tool_name="Read", tool_input={})))
            times.append(time.time() - start)
        p95 = sorted(times)[94]
        print(f"\nhook overhead p95 {p95 * 1000:.0f} ms")
        self.assertLess(p95, 0.5)
        self.assertIsNone(self.companion.poll())


if __name__ == "__main__":
    unittest.main()
