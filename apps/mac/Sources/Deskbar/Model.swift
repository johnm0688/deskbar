import AppKit
import DeskbarCore
import ServiceManagement
import SwiftUI

// SwiftUI has types with these names too.
typealias Widget = DeskbarCore.Widget
typealias Layout = DeskbarCore.Layout

/// Copies server state to the main thread for the views, and carries changes back.
final class Model: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var requests: [Pending] = []
    @Published var policy: [String: [String]] = [:]
    @Published var config = Config()
    @Published var online: [String: JSON] = [:]
    @Published var layoutProblems: [String: String] = [:]
    @Published var widgets: [Widget] = []
    @Published var tasks: [TasksProvider.Task] = []
    @Published var update: (device: String, progress: Double, outcome: String?)?
    @Published var pairing: PairingSession.Step?
    let server: Server, taskList = TasksProvider(url: Paths.tasks)
    private var session: PairingSession?, port: SerialPort?, knock: Timer?
    private var active = Config()
    private var reminders: RemindersLink?, call: CallProvider?
    @Published var remindersProblem = ""

    init(server: Server) {
        self.server = server
        server.onUpdate = { [weak self] in self?.refresh() }
        server.onFocusFinished = { DispatchQueue.main.async { NSSound(named: "Glass")?.play() } }
        server.engine.onReviewOnMac = { s in DispatchQueue.main.async { Model.open(s) } }
        taskList.onChange = { [weak self] list in
            self?.server.queue.async { self?.reminders?.sync() }
            DispatchQueue.main.async { self?.tasks = list }
        }
        server.queue.async { server.add(self.taskList); self.refresh(); self.applyProviders(server.config, force: true) }

        let distributed = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributed.addObserver(forName: .init(name), object: nil, queue: nil) { [weak self] _ in
                server.queue.async { server.setLocked(locked); self?.call?.setLocked(locked) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            server.queue.async { server.frontApp = app }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
            server.queue.sync { server.engine.returnToMac() }
        }
    }

    /// Runs on the server queue.
    private func refresh() {
        let e = server.engine, peers = server.peers
        let online = Dictionary(peers.map { ($0.id, $0.info) }) { $1 }
        let problems = Dictionary(peers.map { ($0.id, $0.layoutProblem) }) { $1 }
        let copy = (e.orderedSessions, e.pending, e.policy.commands, server.config, server.widgets.values.sorted { $0.id < $1.id })
        DispatchQueue.main.async {
            (self.sessions, self.requests, self.policy, self.config, self.widgets) = copy
            (self.online, self.layoutProblems) = (online, problems)
        }
    }

    func changePolicy(_ body: @escaping (Policy) -> Void) {
        server.queue.async { body(self.server.engine.policy); self.server.engine.onChange() }
    }
    func change(_ body: @escaping (inout Config) -> Void) {
        server.queue.async { self.server.change(body); self.applyProviders(self.server.config) }
    }
    /// A two-way link to one setting.
    func bind<T>(_ path: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding { self.config[keyPath: path] } set: { value in
            self.config[keyPath: path] = value
            self.change { $0[keyPath: path] = value }
        }
    }

    private func applyProviders(_ c: Config, force: Bool = false) {
        func apply(_ id: String, _ changed: Bool, _ on: Bool, _ make: () -> Provider) {
            guard force || changed else { return }
            if on { server.add(make()) } else { server.remove(provider: id) }
        }
        apply("calendar", c.calendar != active.calendar, c.calendar.enabled) { CalendarProvider(c.calendar) }
        apply("weather", c.weather != active.weather, c.weather.enabled) { WeatherProvider(c.weather) }
        apply("music", c.music != active.music, c.music) { MusicProvider() }
        apply("home", c.home != active.home, c.home.enabled && !c.home.entities.isEmpty) {
            HomeProvider(c.home, token: server.secrets.get("home").map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        apply("builds", c.builds != active.builds, c.builds) { [server] in
            BuildsProvider(folders: {
                server.queue.sync { server.engine.orderedSessions.filter { !$0.root.isEmpty }.map { ($0.project, $0.root, $0.branch) } }
            }, open: { url in NSWorkspace.shared.open(url) })
        }
        apply("call", c.calls != active.calls, c.calls) {
            let provider = CallProvider(control: ZoomControl(), notes: SpeechNotes(), addTask: { [taskList] in taskList.add($0) }, edit: { Model.editTask($0, taskList: self.taskList) })
            call = provider
            return provider
        }
        if !c.calls { call = nil }
        if force || c.reminders != active.reminders {
            reminders?.stop()
            reminders = c.reminders ? RemindersLink(taskList) : nil
            reminders?.onProblem = { text in DispatchQueue.main.async { self.remindersProblem = text } }
            reminders?.start()
        }
        active = c
    }
    /// Zoom's menus can only be read with Accessibility access. macOS shows its own prompt.
    static func askForAccessibility() { AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }

    static func editTask(_ text: String, taskList: TasksProvider) {
        DispatchQueue.main.async {
            let field = NSTextField(string: text), alert = NSAlert()
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            alert.messageText = "Add a task"
            alert.accessoryView = field
            alert.addButton(withTitle: "Add")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            NSApplication.shared.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { taskList.add(field.stringValue) }
        }
    }
    func setHomeToken(_ token: String) {
        server.queue.async {
            self.server.secrets.set("home", token.isEmpty ? nil : Data(token.utf8))
            self.applyProviders(self.server.config, force: true)
        }
    }

    // MARK: Pairing

    func pair(port path: String, ssid: String, password: String, host: String) {
        endPairing()
        let number = server.queue.sync { server.freePort() }
        let session = PairingSession(network: .init(ssid: ssid, password: password, host: host, port: number)) { [weak self] in self?.port?.write($0) }
        port = SerialPort(path, queue: .main, onData: { [weak session] in session?.receive($0) }, onClose: { [weak self] in
            if self?.pairing != .done { self?.pairing = .failed("The USB connection closed.") }
        })
        guard port != nil else { pairing = .failed("Could not open that USB port."); return }
        session.onStep = { [weak self, weak session] step in
            guard let self else { return }
            self.pairing = step
            if step == .done, let session, let device = session.device {
                self.server.queue.async { self.server.add(device, key: session.key) }
            }
        }
        self.session = session
        pairing = .looking
        session.knock()
        knock = .scheduledTimer(withTimeInterval: 1, repeats: true) { _ in session.knock() }
    }
    func confirmPairing() { session?.confirm() }
    func endPairing() {
        if let step = pairing, step != .done { session?.cancel() }
        knock?.invalidate()
        port?.close()
        (knock, port, session, pairing) = (nil, nil, nil, nil)
    }

    func install(_ url: URL, on device: String) {
        guard let data = try? Data(contentsOf: url), let image = FirmwareImage(data) else {
            update = (device, 0, "That file is not Deskbar firmware."); return
        }
        update = (device, 0, nil)
        server.queue.async {
            self.server.update(device, with: image) { progress, outcome in
                DispatchQueue.main.async { self.update = (device, progress, outcome) }
            }
        }
    }

    // MARK: Opening things

    /// Brings forward the app this agent runs in. Never types into it.
    static func open(_ session: Session?) {
        let ids = [session?.host, session?.provider == "codex" ? "com.openai.codex" : "com.anthropic.claudefordesktop"].compactMap { $0 }
        guard let url = ids.lazy.filter({ !$0.isEmpty }).compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else { NSSound.beep(); return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    static var simulator: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/deskbar-sim") }
    static func openSimulator(_ arguments: [String] = []) {
        guard FileManager.default.isExecutableFile(atPath: simulator.path) else { return }
        let process = Process()
        process.executableURL = simulator
        process.arguments = arguments
        try? process.run()
    }
    /// The panels the simulator supports, from the same list the firmware uses.
    static let profiles: [(id: String, name: String)] = {
        let process = Process(), pipe = Pipe()
        process.executableURL = simulator
        process.arguments = ["--list"]
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t").map(String.init)
            return f.count == 4 ? (f[0], f[3]) : nil
        }
    }()

    static var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    }

    /// Quits when everything is removed. Otherwise returns what is left.
    func uninstall() -> [String] {
        endPairing()
        let problems = server.queue.sync {
            Uninstaller.run(installers: HookInstaller.Agent.allCases.map { HookInstaller($0, helper: Model.helper) },
                            devices: server.config.devices.map(\.id), secrets: server.secrets, directory: Paths.directory)
        }
        guard problems.isEmpty else { return problems }
        Model.opensAtLogin = false
        exit(0)  // Straight away, so nothing is saved again.
    }

    /// Versions and connection events only: no commands, folders, names, network details or keys.
    func diagnostics() -> String {
        let info = Bundle.main.infoDictionary
        let hooks = HookInstaller.Agent.allCases.map { "\($0.name) hooks: \(HookInstaller($0, helper: Model.helper).state())" }
        let displays = online.values.map { "Display: \($0["board"] ?? "?") \($0["width"] ?? "?")x\($0["height"] ?? "?") firmware \($0["firmware"] ?? "?") free \($0["free_memory"] ?? "?")" }
        let log = server.queue.sync { server.log }
        return (["Deskbar \(info?["CFBundleShortVersionString"] ?? "?")", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                 "Sessions: \(sessions.count), open requests: \(requests.count), widgets: \(widgets.map(\.kind.rawValue).joined(separator: " "))"] + hooks + displays + [""] + log)
            .joined(separator: "\n")
    }
    static var helper: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/deskbar-hook").path }
}
