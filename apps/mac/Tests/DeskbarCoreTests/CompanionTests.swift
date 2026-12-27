import XCTest
@testable import DeskbarCore

final class FakeWire: Wire {
    var onMessage: (Data) -> Void = { _ in }
    var onClose: () -> Void = {}
    var sent: [JSON] = []
    private var open = true, seq = 0
    func send(_ data: Data) { sent.append(decodeObject(data)!) }
    func close() { if open { open = false; onClose() } }
    func say(_ type: String, _ fields: JSON = [:], dev: String = "d1", seq: Int? = nil) {
        self.seq = seq ?? self.seq + 1
        onMessage(encodeLine(fields.merging(["v": 1, "type": type, "dev": dev, "seq": self.seq]) { $1 }))
    }
    func types() -> [String] { sent.compactMap { $0["type"] as? String } }
    func last(_ type: String) -> JSON? { sent.last { $0["type"] as? String == type } }
}
final class MemorySecrets: SecretStore {
    var values: [String: Data] = [:]
    func get(_ name: String) -> Data? { values[name] }
    func set(_ name: String, _ value: Data?) { values[name] = value }
}
final class FakeProvider: Provider {
    let id: String
    var publish: (Widget) -> Void = { _ in }, performed: [String] = [], stopped = false
    init(_ id: String) { self.id = id }
    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) { self.publish = publish }
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) { performed.append("\(widget).\(action).\(item)"); done(nil) }
    func stop() { stopped = true }
}

final class CompanionTests: XCTestCase {
    var server: Server!, secrets = MemorySecrets()
    override func setUp() {
        secrets = MemorySecrets()
        server = Server(engine: Engine(policy: Policy(url: nil)), secrets: secrets, loopbackOnly: true)
    }
    func connect(device: String? = "d1") -> FakeWire {
        let wire = FakeWire()
        server.queue.sync { server.accept(wire, device: device); wire.say("hello", ["board": "test"]) }
        return wire
    }
    func settle() { server.queue.sync {}; server.queue.sync {} }

    // MARK: Protocol

    func testWelcomeEndsWithSnapshotAndNumbersMessages() {
        let wire = connect()
        XCTAssertEqual(wire.types(), ["time", "layout", "settings", "focus", "snapshot"])
        XCTAssertEqual(wire.sent.map { $0["seq"] as! Int }, Array(1...5))
        for m in wire.sent { for key in ["v", "id", "dev", "seq", "ts", "type", "src"] { XCTAssertNotNil(m[key], key) } }
    }
    func testDuplicateWrongDeviceAndMalformedMessages() {
        let wire = connect()
        server.queue.sync { wire.say("action", ["ref": 1, "widget": "x", "action": "y"], seq: 1) }
        XCTAssertNil(wire.last("result"), "a repeated number is ignored")
        server.queue.sync { wire.say("action", dev: "someone-else") }
        XCTAssertTrue(server.peers.isEmpty)
        for bad in ["[]", "nonsense", #"{"v":2,"type":"hello","seq":1,"dev":"d1"}"#, #"{"v":1,"type":"decision","seq":1,"dev":"d1"}"#] {
            let wire = FakeWire()
            var closed = false
            server.queue.sync {
                server.accept(wire, device: "d1")
                let after = wire.onClose
                wire.onClose = { closed = true; after() }
                wire.onMessage(Data(bad.utf8))
            }
            XCTAssertTrue(closed, bad)
        }
    }
    func testReconnectReplacesOldLink() {
        let old = connect(), new = connect()
        XCTAssertEqual(server.peers.count, 1)
        server.queue.sync { new.say("resync") }
        XCTAssertEqual(new.types().last, "snapshot")
        old.onMessage(Data())
        XCTAssertEqual(server.engine.displays, 1)
    }

    // MARK: Widgets

    func testOnlyOfferedActionsReachAProvider() {
        let provider = FakeProvider("lamp"), wire = connect()
        server.queue.sync { server.add(provider) }
        var w = Widget("lamp", .toggle, icon: "light", title: "Lamp", value: "On")
        w.actions = [.init("toggle", "Off")]
        provider.publish(w); settle()
        XCTAssertEqual(wire.last("widget")?["value"] as? String, "On")
        for (ref, action) in [(1, "toggle"), (2, "explode"), (3, "toggle_item")] {
            server.queue.sync { wire.say("action", ["ref": ref, "widget": "lamp", "action": action, "item": ""]) }
            settle()
            XCTAssertEqual(wire.last("result")?["ok"] as? Bool, ref == 1)
        }
        XCTAssertEqual(provider.performed, ["lamp.toggle."])
        server.queue.sync { server.remove(provider: "lamp") }
        XCTAssertTrue(provider.stopped)
        XCTAssertEqual(wire.types().last, "widget_remove")
        provider.publish(w); settle()
        XCTAssertNil(server.widgets["lamp"], "a stopped provider cannot publish")
    }
    func testAWidgetHasOneOwner() {
        let a = FakeProvider("a"), b = FakeProvider("b")
        server.queue.sync { server.add(a); server.add(b) }
        a.publish(Widget("w", .text, icon: "", title: "A")); settle()
        b.publish(Widget("w", .text, icon: "", title: "B")); settle()
        XCTAssertEqual(server.widgets["w"]?.title, "A")
    }
    func testLockHidesEverythingAndStopsReplies() {
        let provider = FakeProvider("calendar"), wire = connect()
        server.queue.sync { server.add(provider) }
        provider.publish(Widget("calendar", .event, icon: "calendar", title: "Dentist", value: "Private matter")); settle()
        var reply: Data?? = nil
        let id = server.queue.sync {
            server.engine.handle(["hook_event_name": "PermissionRequest", "session_id": "s", "cwd": "/w/secret", "tool_name": "Bash", "tool_input": ["command": "ls"]]) { reply = .some($0) }
        }
        XCTAssertNotNil(id)
        wire.sent = []
        server.queue.sync { server.setLocked(true) }
        XCTAssertEqual(reply, .some(nil), "handed back to the Mac")
        XCTAssertNotNil(server.engine.decide(request: id!, choice: "deny"))
        Thread.sleep(forTimeInterval: 0.05); settle()
        let text = wire.sent.map { String(decoding: encodeLine($0), as: UTF8.self) }.joined()
        for word in ["Dentist", "matter", "secret"] { XCTAssertFalse(text.contains(word), word) }
        XCTAssertEqual(wire.last("snapshot")?["locked"] as? Bool, true)
        server.queue.sync { server.setLocked(false) }
        XCTAssertEqual(wire.last("widget")?["title"] as? String, "Dentist")
    }

    // MARK: Settings and layout

    func testLayoutRevisionsRiseAndBadLayoutsAreKeptOut() {
        let wire = connect()
        server.queue.sync { server.change { $0.layout.pages = [Page("One", [Tile("clock")])] } }
        XCTAssertEqual(wire.last("layout")?["revision"] as? Int, 1)
        server.queue.sync { server.change { $0.layout.pages = [] } }
        XCTAssertEqual(server.config.layout.pages.count, 1)
        server.queue.sync { server.change { $0.deviceLayouts["d1"] = Layout(pages: [Page("Mine", [Tile("tasks", span: 3)])]) } }
        XCTAssertGreaterThan(wire.last("layout")?["revision"] as! Int, 0)
        XCTAssertEqual(server.config.layout(for: "other").pages[0].name, "One")
        for t in Layout.templates { XCTAssertNil(t.layout.problem(), t.name) }
        XCTAssertNotNil(Layout(pages: [Page("x", [Tile("a", span: 4)])]).problem())
    }
    func testConfigSurvivesDamageAndOlderVersions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var c = Config(); c.historyHours = 1; c.weather.place = "Truro"; c.save(url)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(Config.load(url).weather.place, "Truro")
        try Data(#"{"historyHours":"soon","display":{"brightness":50},"future":1}"#.utf8).write(to: url)
        XCTAssertEqual(Config.load(url).historyHours, 24)
        XCTAssertEqual(Config.load(url).display.brightness, 50)
        XCTAssertEqual(Config.load(url).display.idle_minutes, 10)
        try Data("garbage".utf8).write(to: url)
        XCTAssertEqual(Config.load(url).historyHours, 24)
    }
    func testNewestFocusChangeWins() {
        var f = FocusTimer()
        XCTAssertTrue(f.merge(["length_ms": 60000, "remaining_ms": 30000, "running": true, "age_ms": 1000], 100))
        XCTAssertFalse(f.merge(["length_ms": 60000, "remaining_ms": 60000, "running": false, "age_ms": 5000], 100))
        XCTAssertEqual(f.left(110), 20)
        XCTAssertFalse(f.merge(["length_ms": 60000, "remaining_ms": 90000, "running": true, "age_ms": 0], 200))
    }

    // MARK: Pairing

    func testPairingSendsSecretsOnlyAfterBothSidesAgree() {
        for displayFirst in [true, false] {
            var out: [String] = []
            let s = PairingSession(network: .init(ssid: "Home", password: "hunter2", host: "mac.local", port: 47001)) { out.append(String(decoding: $0, as: UTF8.self)) }
            s.knock()
            s.receive(Data("I (31) boot: noise\r\n@DB {\"t\":\"hello\",\"id\":\"deskbar-ab12\",\"board\":\"b\",\"nonce\":\"\(String(repeating: "0", count: 32))\",\"width\":1920,".utf8))
            XCTAssertEqual(s.step, .looking, "partial line")
            s.receive(Data("\"height\":480,\"dpi\":225}\n".utf8))
            guard case .confirm(let code) = s.step else { return XCTFail() }
            XCTAssertEqual(code.count, 7)
            if displayFirst { s.receive(Data("@DB {\"t\":\"agree\"}\n".utf8)) } else { s.confirm() }
            XCTAssertFalse(out.joined().contains("hunter2"))
            if displayFirst { s.confirm() } else { s.receive(Data("@DB {\"t\":\"agree\"}\n".utf8)) }
            XCTAssertTrue(out.joined().contains("hunter2"))
            XCTAssertEqual(s.step, .sending)
            s.receive(Data("@DB {\"t\":\"saved\"}\n".utf8))
            XCTAssertEqual(s.step, .done)
        }
        // The display computes the same code. tests/core_tests.cpp checks this value too.
        XCTAssertEqual(PairingSession.code(String(repeating: "a", count: 32), String(repeating: "b", count: 32), "deskbar-test"), PairingVector.code)
    }
    func testRevokingDeletesTheKey() {
        server.queue.sync { server.add(PairedDevice(id: "d1", name: "D", board: "b", width: 1, height: 1, dpi: 1, port: server.freePort()), key: randomBytes(32)) }
        XCTAssertEqual(secrets.values.count, 1)
        let wire = connect()
        server.queue.sync { server.revoke("d1") }
        XCTAssertTrue(secrets.values.isEmpty && server.config.devices.isEmpty && server.peers.isEmpty)
        _ = wire
    }

    // MARK: Hooks

    func testInstallerKeepsEverythingElseExactly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let original = """
        {
          "zebra": 1.50,
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "say \\"done\\" é/x"
                  }
                ]
              }
            ]
          },
          "alpha": [
            true,
            null
          ]
        }

        """
        try Data(original.utf8).write(to: file)
        let i = HookInstaller(.claude, helper: "/Apps/It's/Deskbar.app/Contents/Helpers/deskbar-hook", file: file)
        XCTAssertEqual(i.state(), .missing)
        let plan = try i.plan(install: true)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original, "planning writes nothing")
        XCTAssertFalse(plan.diff.contains("\n- ") && plan.diff.contains("zebra"))
        let backup = try i.apply(plan)
        XCTAssertEqual(try String(contentsOf: backup!, encoding: .utf8), original)
        XCTAssertEqual(i.state(), .installed)
        XCTAssertTrue(try i.plan(install: true).isEmpty, "installing twice changes nothing")
        XCTAssertEqual(HookInstaller(.claude, helper: "/New/Deskbar.app/Contents/Helpers/deskbar-hook", file: file).state(), .needsRepair)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("say \\\"done\\\" é/x"))
        let removal = try i.plan(install: false)
        try Data("{}".utf8).write(to: file)
        XCTAssertThrowsError(try i.apply(removal), "changed since review")
        try Data(plan.after.utf8).write(to: file)
        try i.apply(try i.plan(install: false))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        try Data("{ broken".utf8).write(to: file)
        XCTAssertEqual(i.state(), .unreadable)
        XCTAssertThrowsError(try i.plan(install: true))
    }

    func testUninstallRemovesOnlyDeskbar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), data = dir.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json"), other = dir.appendingPathComponent("other.json")
        let original = "{\n  \"hooks\": {\n    \"Stop\": [\n      {\n        \"hooks\": [\n          {\n            \"type\": \"command\",\n            \"command\": \"say hi\"\n          }\n        ]\n      }\n    ]\n  }\n}\n"
        try Data(original.utf8).write(to: settings)
        let i = HookInstaller(.claude, helper: "/A/Deskbar.app/Contents/Helpers/deskbar-hook", file: settings)
        try i.apply(try i.plan(install: true))
        let secrets = FileSecretStore(data)
        for name in ["home", "device-a", "device-b"] { secrets.set(name, Data([1])) }
        for name in ["config.json", "policy.json", "mine.txt"] { try Data("{}".utf8).write(to: data.appendingPathComponent(name)) }

        // A file that cannot be read stops the uninstall before anything else is lost.
        let good = try String(contentsOf: settings, encoding: .utf8)
        try Data("{ broken".utf8).write(to: settings)
        XCTAssertEqual(Uninstaller.run(installers: [i], devices: ["a"], secrets: secrets, directory: data).count, 1)
        XCTAssertNotNil(secrets.get("device-a"))
        try Data(good.utf8).write(to: settings)

        let codex = HookInstaller(.codex, helper: "/A/Deskbar.app/Contents/Helpers/deskbar-hook", file: other)
        XCTAssertEqual(Uninstaller.run(installers: [i, codex], devices: ["a"], secrets: secrets, directory: data), [])
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).sorted(), ["mine.txt", "test-secret-device-b"])
    }

    // MARK: Projects

    func testProjectComesFromWhereTheAgentWorks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ path: String, _ text: String) throws {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try file("anything/.git/HEAD", "ref: refs/heads/feat/x\n")
        try file("anything/src/deep/a", "")
        try file("anything/.git/worktrees/wt/HEAD", "ref: refs/heads/other\n")
        try file("wt/.git", "gitdir: \(dir.path)/anything/.git/worktrees/wt\n")
        XCTAssertEqual(Repo.inspect(dir.path + "/anything/src/deep").project, "anything")
        XCTAssertEqual(Repo.inspect(dir.path + "/anything/src/deep").branch, "feat/x")
        XCTAssertEqual(Repo.inspect(dir.path + "/wt").project, "anything")
        XCTAssertEqual(Repo.inspect(dir.path + "/wt").branch, "other")
        XCTAssertEqual(Repo.inspect("/nowhere/plain-folder"), Repo(project: "plain-folder", branch: "", root: "/nowhere/plain-folder"))
    }

    // MARK: Providers

    func testTasksToggleAndPersist() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let p = TasksProvider(url: url)
        p.add("  One "); p.add(""); p.add("Two")
        let id = p.tasks[0].id
        p.perform(widget: "tasks", action: "toggle_item", item: id) { XCTAssertNil($0) }
        XCTAssertEqual(TasksProvider.widget(p.tasks).value, "1 of 2")
        XCTAssertNotNil(TasksProvider(url: url).tasks[0].done)
        p.perform(widget: "tasks", action: "toggle_item", item: id) { XCTAssertNil($0) }
        XCTAssertNil(p.tasks[0].done)
        p.edit { $0[0].done = Date(timeIntervalSinceNow: -3 * 86400) }
        XCTAssertEqual(p.tasks.map(\.text), ["Two"])
        p.perform(widget: "tasks", action: "toggle_item", item: "gone") { XCTAssertNotNil($0) }
    }
    func testBuildsFollowTheAgentsRepositories() {
        var asked: [String] = [], opened: URL?, shown: Widget?
        let p = BuildsProvider(folders: { [("one", "/r/one", "main"), ("one", "/r/one", "main"), ("two", "/r/two", "dev")] }, open: { opened = $0 }) { root, branch in
            asked.append(root)
            return ["status": "completed", "conclusion": root == "/r/two" ? "failure" : "success", "workflowName": "CI", "headBranch": branch, "url": "https://example.com" + root]
        }
        p.refresh { shown = $0 }
        XCTAssertEqual(asked, ["/r/one", "/r/two"])
        XCTAssertEqual(shown?.title, "two")
        XCTAssertEqual(shown?.value, "Build failed")
        p.perform(widget: "builds", action: "open", item: "") { XCTAssertNil($0) }
        XCTAssertEqual(opened?.path, "/r/two")
    }
    func testHomeAssistantStaysWithinLimits() {
        let climate: JSON = ["state": "heat", "attributes": ["temperature": 21.5, "max_temp": 22, "target_temp_step": 1]]
        XCTAssertEqual((HomeProvider.call("climate.a", "up", climate)?["service_data"] as? JSON)?["temperature"] as? Double, 22)
        XCTAssertNil(HomeProvider.call("lock.front", "toggle", ["state": "locked"]))
        XCTAssertTrue(HomeProvider.widget("lock.front", ["state": "locked"], main: false).actions.isEmpty)
        XCTAssertEqual(HomeProvider.widget("light.a", ["state": "unavailable"], main: true).status, .unavailable)
        XCTAssertEqual(HomeProvider.call("light.a", "toggle", ["state": "on"])?["service"] as? String, "turn_off")
        XCTAssertEqual(HomeProvider.socketURL("https://ha.local:8123/x")?.absoluteString, "wss://ha.local:8123/api/websocket")
        XCTAssertNil(HomeProvider.socketURL("file:///etc"))
    }
    func testWeather() {
        XCTAssertEqual(WeatherProvider.widget(["current": ["temperature_2m": 11.6, "weather_code": 2]], place: "Home")?.value, "12°")
        XCTAssertNil(WeatherProvider.widget(["error": true], place: ""))
    }

    // MARK: Calls, notes and reminders

    private final class FakeCall: CallControl {
        let lock = NSLock()
        var now: CallState? = CallState(app: "Zoom", muted: false, cameraOff: nil, canLeave: true), works = true
        func state() -> CallState? { lock.withLock { now } }
        func press(_ b: CallButton) -> Bool {
            lock.withLock { if works { if b == .leave { now = nil } else { now?.muted?.toggle() } }; return true }
        }
    }
    private final class FakeNotes: NoteSource {
        var lines: ([String]) -> Void = { _ in }, on = false
        func start(lines: @escaping ([String]) -> Void, failed: @escaping (String) -> Void) { (self.lines, on) = (lines, true) }
        func stop() { on = false }
    }
    private func act(_ p: Provider, _ action: String) -> String? {
        let done = expectation(description: action)
        var out: String?
        p.perform(widget: "call", action: action, item: "") { out = $0; done.fulfill() }
        wait(for: [done], timeout: 5)
        return out
    }
    func testCallButtonsNeedProof() {
        let app = FakeCall(), notes = FakeNotes(), lock = NSLock()
        var shown: Widget?, added: [String] = []
        func now() -> Widget? { Thread.sleep(forTimeInterval: 0.05); return lock.withLock { shown } }
        let p = CallProvider(control: app, notes: notes, patience: 0.2, addTask: { added.append($0) }, edit: { _ in })
        p.start({ w in lock.withLock { shown = w } }, remove: { _ in lock.withLock { shown = nil } })
        XCTAssertEqual(now()?.actions.map(\.id), ["mute", "note", "leave"], "no camera button when its state is unknown")
        XCTAssertEqual(now()?.actions.last?.confirm.isEmpty, false)
        XCTAssertNil(act(p, "mute"))
        XCTAssertEqual(now()?.detail, "Muted")
        app.works = false
        XCTAssertEqual(act(p, "mute"), "Zoom did not confirm it")
        app.works = true

        XCTAssertFalse(notes.on, "never listens until asked")
        XCTAssertNil(act(p, "note"))
        XCTAssertEqual(now()?.title, "Listening on this Mac")
        XCTAssertEqual(now()?.actions.map(\.id), ["stop"])
        notes.lines(["check the build", "send the notes"])
        XCTAssertEqual(now()?.value, "send the notes")
        XCTAssertNil(act(p, "earlier"))
        notes.lines(["check the build", "send the notes", "more talk"])
        XCTAssertEqual(now()?.value, "check the build", "the chosen line stays while people talk")
        XCTAssertNil(act(p, "add"))
        XCTAssertEqual(added, ["check the build"])
        XCTAssertFalse(notes.on)
        XCTAssertNil(act(p, "note"))
        p.setLocked(true)
        XCTAssertEqual(act(p, "mute"), "The call has ended")
        XCTAssertFalse(notes.on, "locking stops listening")
        p.setLocked(false)
        XCTAssertNil(act(p, "leave"))
        XCTAssertNil(now())
        XCTAssertEqual(added.count, 1)
    }
    func testNotesBreakAtPauses() {
        XCTAssertEqual(CallProvider.lines([("check", 0, 0.3), ("this", 0.4, 0.2), ("then", 3, 0.2)]), ["check this", "then"])
        XCTAssertEqual(CallProvider.lines([]), [])
    }
    func testReminderSync() {
        typealias R = ReminderSync.Remote
        var a = TasksProvider.Task("new here"), b = TasksProvider.Task("ticked here"), c = TasksProvider.Task("gone there"), d = TasksProvider.Task("deleted here"), e = TasksProvider.Task("old name")
        (b.remote, b.done, b.edited) = ("b", Date(), true); c.remote = "c"; (d.remote, d.deleted) = ("d", true); e.remote = "e"
        a.done = nil
        var tasks = [a, b, c, d, e]
        let remote = [R(id: "b", text: "ticked here", done: false), R(id: "d", text: "deleted here", done: false), R(id: "e", text: "new name", done: true),
                      R(id: "f", text: "from phone", done: false), R(id: "g", text: "finished long ago", done: true)]
        XCTAssertEqual(ReminderSync.merge(&tasks, remote), [.create(task: a.id, text: "new here", done: false), .update(R(id: "b", text: "ticked here", done: true)), .delete("d")])
        XCTAssertEqual(tasks.map(\.text), ["new here", "ticked here", "new name", "from phone"])
        XCTAssertNotNil(tasks[2].done)
        tasks[0].remote = "a"
        let settled = tasks.map { R(id: $0.remote!, text: $0.text, done: $0.done != nil) }, before = tasks
        XCTAssertEqual(ReminderSync.merge(&tasks, settled), [], "nothing left to do")
        XCTAssertEqual(tasks, before)

        tasks[1].deleted = true
        ReminderSync.forget(&tasks)
        XCTAssertEqual(ReminderSync.merge(&tasks, []).count, 3, "a missing list never deletes tasks here")
        XCTAssertEqual(tasks.count, 3)
        let long = String(repeating: "long title ", count: 10)
        XCTAssertEqual(ReminderSync.title(long, long.clipped(70)), long)
        XCTAssertEqual(ReminderSync.title("old", "new"), "new")
    }
    func testFollowPrefersCallsThenMeetingsThenApps() {
        var f = Follow()
        f.apps = [.init(app: "a.music", name: "Music", widget: "music")]
        XCTAssertNil(f.target(app: "x", inCall: true, meetingSoon: true), "off until chosen")
        XCTAssertEqual(f.target(app: "a.music", inCall: true, meetingSoon: true), "music")
        (f.calls, f.meetings) = (true, true)
        XCTAssertEqual(f.target(app: "a.music", inCall: true, meetingSoon: true), "call")
        XCTAssertEqual(f.target(app: "a.music", inCall: false, meetingSoon: true), "calendar")
    }

    func testDisplaysAreToldWhichWidgetToShowOnce() {
        let wire = connect(), calls = FakeProvider("call")
        server.queue.sync {
            server.change { $0.follow.calls = true; $0.follow.apps = [.init(app: "a.music", name: "Music", widget: "music")] }
            server.add(calls)
        }
        calls.publish(Widget("call", .event, icon: "call", title: "Zoom")); settle()
        XCTAssertEqual(wire.last("show")?["widget"] as? String, "call")
        server.queue.sync { server.frontApp = "a.music" }
        XCTAssertEqual(wire.types().filter { $0 == "show" }.count, 1, "the call still comes first")
        server.queue.sync { server.remove(provider: "call") }
        XCTAssertEqual(wire.last("show")?["widget"] as? String, "music")
        server.queue.sync { server.frontApp = "another" }
        XCTAssertEqual(wire.last("show")?["widget"] as? String, "")
    }

    // MARK: Agents and firmware

    func testCodexResultsNeedAnExitCode() {
        func finish(_ extra: JSON) -> String? {
            let e = Engine(policy: Policy(url: nil))
            e.handle(["hook_event_name": "PostToolUse", "provider": "codex", "session_id": "s", "cwd": "/w/a", "tool_name": "Bash", "tool_input": ["command": "npm test"]].merging(extra) { $1 }) { _ in }
            e.handle(["hook_event_name": "Stop", "provider": "codex", "session_id": "s", "cwd": "/w/a"]) { _ in }
            return e.sessions["codex:local:s"]?.activity
        }
        XCTAssertEqual(finish([:]), "Turn finished")
        XCTAssertEqual(finish(["exit_code": 0]), "Tests passed")
        XCTAssertEqual(finish(["exit_code": 1]), "Tests failed")
    }
    func testHistoryCanBeOffOrCleared() {
        let e = Engine(policy: Policy(url: nil))
        let stop: JSON = ["hook_event_name": "Stop", "session_id": "s", "cwd": "/w/a"]
        e.handle(stop) { _ in }
        XCTAssertEqual(e.activity.count, 1)
        e.clearHistory()
        XCTAssertTrue(e.activity.isEmpty && e.sessions.isEmpty)
        e.historyHours = 0
        e.handle(stop) { _ in }
        XCTAssertTrue(e.activity.isEmpty)
    }
    func testFirmwareTransfer() {
        var bytes = [UInt8](repeating: 0, count: 20000)
        bytes[0] = 0xE9
        bytes.replaceSubrange(32..<36, with: [0x32, 0x54, 0xCD, 0xAB])
        bytes.replaceSubrange(48..<53, with: Array("1.2.3".utf8))
        bytes.replaceSubrange(80..<92, with: Array("deskbar-test".utf8))
        let image = FirmwareImage(Data(bytes))!
        XCTAssertEqual(image.version, "1.2.3")
        XCTAssertNil(FirmwareImage(Data(repeating: 0, count: 500)))
        let wire = connect()
        var outcome: String?
        server.queue.sync { server.update("d1", with: image) { outcome = $1 ?? outcome } }
        XCTAssertEqual(wire.last("ota_begin")?["size"] as? Int, 20000)
        var received = Data()
        for _ in 0..<3 {
            server.queue.sync { wire.say("ota_ack", ["ok": true, "next": received.count]) }
            let chunk = wire.last("ota_chunk")!
            XCTAssertEqual(chunk["offset"] as? Int, received.count)
            XCTAssertLessThan(encodeLine(chunk).count, Peer.maxFrame)
            received += Data(base64Encoded: chunk["data"] as! String)!
        }
        XCTAssertEqual(received, image.data)
        server.queue.sync { wire.say("ota_ack", ["ok": true, "next": 20000]) }
        XCTAssertEqual(wire.types().last, "ota_end")
        server.queue.sync { wire.say("ota_ack", ["ok": true, "next": 20000, "done": true]) }
        XCTAssertEqual(outcome, "")
        server.queue.sync { server.update("d1", with: image) { outcome = $1 }; wire.say("ota_ack", ["ok": false, "next": 0, "reason": "Bad signature"]) }
        XCTAssertEqual(outcome, "Bad signature")
    }

    // MARK: Fixtures

    /// Recorded event sequences in fixtures/hooks, each with the state it must produce.
    func testHookFixtures() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../fixtures/hooks").standardized
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertGreaterThan(files.count, 5)
        for file in files {
            let fixture = decodeObject(try Data(contentsOf: file))!, provider = fixture["provider"] as! String, expect = fixture["expect"] as! JSON
            let engine = Engine(policy: Policy(url: nil))
            for event in fixture["events"] as! [JSON] { engine.handle(event.merging(["provider": provider]) { $1 }) { _ in } }
            let session = engine.sessions["\(provider):local:s1"]
            XCTAssertEqual(session.map { "\($0.state)" }, expect["state"] as? String, file.lastPathComponent)
            if let activity = expect["activity"] as? String { XCTAssertEqual(session?.activity, activity, file.lastPathComponent) }
        }
    }
}
enum PairingVector { static let code = "395 183" }
