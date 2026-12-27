import Foundation

public struct CallState: Equatable {
    public var app: String, muted: Bool?, cameraOff: Bool?, canLeave: Bool
    /// Leave a state nil when it cannot be read. Its button is then not shown.
    public init(app: String, muted: Bool?, cameraOff: Bool?, canLeave: Bool) {
        self.app = app; self.muted = muted; self.cameraOff = cameraOff; self.canLeave = canLeave
    }
}
public enum CallButton: String { case mute, camera, leave }

/// A calling app whose state can be read back.
public protocol CallControl: AnyObject {
    func state() -> CallState?
    func press(_ button: CallButton) -> Bool
}
/// Turns speech into lines, on this Mac only. `lines` replaces everything heard so far.
public protocol NoteSource: AnyObject {
    func start(lines: @escaping ([String]) -> Void, failed: @escaping (String) -> Void)
    func stop()
}

/// The current call. A button appears only when its state can be read, and counts as done only
/// when that state changes. Notes are kept in memory and dropped unless a line is added as a task.
public final class CallProvider: Provider {
    public let id = "call"
    static let keep = 20
    private let control: CallControl, notes: NoteSource?, addTask: (String) -> Void, edit: (String) -> Void
    private let queue = DispatchQueue(label: "deskbar.call"), patience: Double
    private var timer: DispatchSourceTimer?, publish: (Widget) -> Void = { _ in }, remove: (String) -> Void = { _ in }
    private var call: CallState?, began = Date(), locked = false
    private var listening = false, lines: [String] = [], back = 0, held: String?, problem = ""

    public init(control: CallControl, notes: NoteSource?, patience: Double = 2, addTask: @escaping (String) -> Void, edit: @escaping (String) -> Void) {
        self.control = control; self.notes = notes; self.patience = patience; self.addTask = addTask; self.edit = edit
    }
    public func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        queue.async {
            (self.publish, self.remove) = (publish, remove)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1)
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
            self.timer = timer
        }
    }
    public func stop() {
        queue.async { self.timer?.cancel(); self.stopListening(); (self.publish, self.remove) = ({ _ in }, { _ in }) }
    }
    /// Listening always ends when the Mac locks.
    public func setLocked(_ on: Bool) { queue.async { self.locked = on; if on { self.stopListening() }; self.refresh() } }

    private func stopListening() {
        if listening { notes?.stop() }
        (listening, lines, back, held) = (false, [], 0, nil)
    }
    private func refresh() {
        let now = control.state()
        if now == nil {
            stopListening()
            problem = ""
            if call != nil { remove("call") }
        } else if call == nil { began = Date() }
        call = now
        if let now { publish(widget(now)) }
    }
    private var line: String? { held ?? (lines.isEmpty ? nil : lines[max(0, lines.count - 1 - back)]) }

    private func widget(_ c: CallState) -> Widget {
        if listening {
            var w = Widget("call", .event, icon: "tasks", color: "orange", title: "Listening on this Mac", value: line ?? "Nothing heard yet",
                           detail: "Nothing is saved until you add it")
            w.actions = (line == nil ? [] : [.init("add", "Add task", style: "primary"), .init("earlier", "Earlier"), .init("edit", "Edit on Mac")]) + [.init("stop", "Stop", style: "danger")]
            return w
        }
        let s = Int(Date().timeIntervalSince(began))
        var w = Widget("call", .event, icon: "call", color: "purple", title: c.app, value: String(format: "%02d:%02d", s / 60, s % 60),
                       detail: !problem.isEmpty ? problem : c.muted.map { $0 ? "Muted" : "Microphone on" } ?? "In a call")
        if let muted = c.muted { w.actions.append(.init("mute", muted ? "Unmute" : "Mute", style: muted ? "primary" : "normal")) }
        if let off = c.cameraOff { w.actions.append(.init("camera", off ? "Camera on" : "Camera off")) }
        w.actions.append(.init("note", "Add task"))
        if c.canLeave { w.actions.append(.init("leave", "Leave", style: "danger", confirm: "Leave the call?")) }
        return w
    }

    public func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        queue.async { [self] in
            defer { refresh() }
            guard !locked, let before = control.state() else { return done("The call has ended") }
            switch action {
            case "mute", "camera", "leave":
                guard let button = CallButton(rawValue: action), control.press(button) else { return done("\(before.app) did not respond") }
                let end = Date().addingTimeInterval(patience)
                repeat {
                    let now = control.state()
                    switch button {
                    case .mute: if now?.muted != before.muted { return done(nil) }
                    case .camera: if now?.cameraOff != before.cameraOff { return done(nil) }
                    case .leave: if now == nil { return done(nil) }
                    }
                    usleep(50_000)
                } while Date() < end
                done("\(before.app) did not confirm it")
            case "note":
                guard let notes else { edit(""); return done(nil) }  // Type it instead.
                (listening, problem) = (true, "")
                notes.start(lines: { [weak self] all in self?.queue.async { self?.heard(all) } }, failed: { [weak self] why in
                    self?.queue.async { guard let self, self.listening else { return }; self.stopListening(); self.problem = why; self.refresh(); self.edit("") }
                })
                done(nil)
            case "stop": stopListening(); done(nil)
            case "earlier":
                held = nil
                back = back + 1 < lines.count ? back + 1 : 0
                held = line  // Stays put while more is said.
                done(nil)
            case "add", "edit":
                guard let line else { return done("Nothing to add") }
                action == "add" ? addTask(line) : edit(line)
                stopListening()
                done(nil)
            default: done("Not available")
            }
        }
    }
    private func heard(_ all: [String]) {
        guard listening else { return }
        lines = Array(all.filter { !$0.isEmpty }.suffix(CallProvider.keep))
        refresh()
    }

    /// Starts a new line after a pause.
    public static func lines(_ words: [(text: String, start: Double, length: Double)], pause: Double = 1.0) -> [String] {
        var out: [String] = [], end = -Double.infinity
        for w in words {
            if w.start - end > pause || (out.last?.count ?? 0) > 60 { out.append(w.text) } else { out[out.count - 1] += " " + w.text }
            end = w.start + w.length
        }
        return out
    }
}

/// Which widget the display should turn to by itself.
public struct Follow: Codable, Equatable {
    public struct Rule: Codable, Equatable { public var app: String, name: String, widget: String
        public init(app: String, name: String, widget: String) { self.app = app; self.name = name; self.widget = widget } }
    public var calls = false, meetings = false
    public var apps: [Rule] = []
    public init() {}
    public func target(app: String, inCall: Bool, meetingSoon: Bool) -> String? {
        if calls, inCall { return "call" }
        if meetings, meetingSoon { return "calendar" }
        return apps.first { $0.app == app }?.widget
    }
}
