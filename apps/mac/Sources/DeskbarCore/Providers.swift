import Foundation

private func after(_ seconds: Double, repeating: Double, _ body: @escaping () -> Void) -> DispatchSourceTimer {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + seconds, repeating: repeating, leeway: .milliseconds(500))
    timer.setEventHandler(handler: body)
    timer.resume()
    return timer
}

// MARK: Tasks

/// Tasks kept on this Mac. Completed ones clear the next day.
public final class TasksProvider: Provider {
    public struct Task: Codable, Equatable, Identifiable {
        public var id: String, text: String, done: Date?
        /// For Apple Reminders: its identifier, and what it has not been told yet.
        public var remote: String?, edited: Bool?, deleted: Bool?
        public init(_ text: String) { id = UUID().uuidString; self.text = text; done = nil }
    }
    public let id = "tasks"
    private let url: URL?, lock = NSLock()
    private var stored: [Task] = []
    private var publish: (Widget) -> Void = { _ in }
    public var onChange: ([Task]) -> Void = { _ in }

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([Task].self, from: data) { stored = list }
    }
    public var tasks: [Task] { lock.withLock { stored.filter { $0.deleted != true } } }

    /// `quietly` is for the Reminders link, which announces its changes itself.
    public func edit(quietly: Bool = false, _ body: (inout [Task]) -> Void) {
        lock.withLock {
            body(&stored)
            stored.removeAll { task in task.done.map { !Calendar.current.isDateInToday($0) } ?? false }
            stored = Array(stored.prefix(200))
            if let url, let data = try? JSONEncoder().encode(stored) { writePrivate(data, to: url) }
        }
        if !quietly { announce() }
    }
    public func announce() {
        let now = tasks
        onChange(now)
        publish(TasksProvider.widget(now))
    }
    public func add(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).clipped(70)
        if !clean.isEmpty { edit { $0.append(Task(clean)) } }
    }

    public func delete(_ id: String) {
        edit { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            if list[i].remote == nil { list.remove(at: i) } else { list[i].deleted = true }
        }
    }

    static func widget(_ tasks: [Task]) -> Widget {
        let done = tasks.filter { $0.done != nil }.count
        var w = Widget("tasks", .list, icon: "tasks", color: "green", title: "Tasks",
                       value: tasks.isEmpty ? "All clear" : "\(done) of \(tasks.count)", detail: tasks.first { $0.done == nil }?.text ?? (tasks.isEmpty ? "Add tasks on your Mac" : "All done"))
        if !tasks.isEmpty { w.progress = Double(done) / Double(tasks.count) }
        w.items = (tasks.filter { $0.done == nil } + tasks.filter { $0.done != nil }).prefix(20).map { .init($0.id, $0.text, done: $0.done != nil) }
        return w
    }
    public func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        self.publish = publish
        edit { _ in }
    }
    /// Tapping again undoes it.
    public func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        var found = false
        edit { list in
            guard let i = list.firstIndex(where: { $0.id == item }) else { return }
            list[i].done = list[i].done == nil ? Date() : nil
            if list[i].remote != nil { list[i].edited = true }
            found = true
        }
        done(found ? nil : "Task was removed")
    }
    public func stop() { publish = { _ in } }
}

// MARK: Weather

/// Current conditions from Open-Meteo. Sends only the coordinates the user entered.
public final class WeatherProvider: Provider {
    public let id = "weather"
    private let settings: Config.Weather
    private var timer: DispatchSourceTimer?
    public init(_ settings: Config.Weather) { self.settings = settings }

    static func widget(_ json: JSON, place: String) -> Widget? {
        guard let now = json["current"] as? JSON, let t = (now["temperature_2m"] as? NSNumber)?.doubleValue,
              let code = (now["weather_code"] as? NSNumber)?.intValue else { return nil }
        let words: String
        switch code {
        case 0: words = "Clear"
        case 1, 2: words = "Partly cloudy"
        case 3: words = "Cloudy"
        case 45, 48: words = "Fog"
        case 51...57: words = "Drizzle"
        case 61...67, 80...82: words = "Rain"
        case 71...77, 85, 86: words = "Snow"
        case 95...99: words = "Thunderstorm"
        default: words = ""
        }
        return Widget("weather", .metric, icon: "weather", color: "blue", title: place.isEmpty ? "Weather" : place, value: "\(Int(t.rounded()))°", detail: words)
    }
    public func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [.init(name: "latitude", value: String(format: "%.2f", settings.latitude)),
                            .init(name: "longitude", value: String(format: "%.2f", settings.longitude)),
                            .init(name: "current", value: "temperature_2m,weather_code")]
        let url = parts.url!, place = settings.place
        timer = after(0, repeating: 900) {
            URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 20)) { data, _, _ in
                if let widget = data.flatMap(decodeObject).flatMap({ WeatherProvider.widget($0, place: place) }) { publish(widget); return }
                var w = Widget("weather", .metric, icon: "weather", title: place.isEmpty ? "Weather" : place, value: "–", detail: "Unavailable")
                w.status = .unavailable
                publish(w)
            }.resume()
        }
    }
    public func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) { done("Nothing to do") }
    public func stop() { timer?.cancel() }
}

// MARK: Builds

/// The latest GitHub Actions run for each repository an agent is working in. Uses the `gh`
/// command and its existing sign-in. Read only.
public final class BuildsProvider: Provider {
    public struct Run: Equatable { public var project: String, workflow: String, branch: String, state: String, url: String }
    public let id = "builds"
    private let folders: () -> [(project: String, root: String, branch: String)]
    private let open: (URL) -> Void
    private let lookup: (String, String) -> JSON?
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var latest: [Run] = []

    /// `folders` is called on any thread.
    public init(folders: @escaping () -> [(project: String, root: String, branch: String)], open: @escaping (URL) -> Void,
                lookup: @escaping (String, String) -> JSON? = BuildsProvider.gh) {
        self.folders = folders; self.open = open; self.lookup = lookup
    }

    public static func gh(_ root: String, _ branch: String) -> JSON? {
        guard let tool = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["run", "list", "--limit", "1", "--json", "status,conclusion,workflowName,headBranch,url"] + (branch.isEmpty ? [] : ["--branch", branch])
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.environment = ProcessInfo.processInfo.environment.merging(["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"]) { $1 }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ((try? JSONSerialization.jsonObject(with: data)) as? [JSON])?.first
    }

    static func widget(_ runs: [Run]) -> Widget {
        let bad = runs.filter { $0.state == "failed" }, active = runs.filter { $0.state == "running" }
        let lead = bad.first ?? active.first ?? runs.first
        var w = Widget("builds", .event, icon: "branch", color: !bad.isEmpty ? "red" : !active.isEmpty ? "blue" : runs.isEmpty ? "" : "green",
                       title: lead?.project ?? "Builds", value: lead.map { "Build " + $0.state } ?? "No builds",
                       detail: lead.map { $0.workflow + ($0.branch.isEmpty ? "" : " · " + $0.branch) } ?? "None for active projects")
        if runs.count > 1 { w.items = runs.map { .init($0.url, "\($0.project): \($0.state)") } }
        if lead != nil { w.actions = [.init("open", "Open on Mac", style: "primary")] }
        return w
    }

    func refresh(_ publish: (Widget) -> Void) {
        var seen = Set<String>(), runs: [Run] = []
        for f in folders() where seen.insert(f.root + "\n" + f.branch).inserted && seen.count <= 6 {
            guard let r = lookup(f.root, f.branch), let url = r["url"] as? String else { continue }
            let state = r["status"] as? String == "completed"
                ? (["success": "passed", "failure": "failed", "timed_out": "failed", "cancelled": "cancelled"][r["conclusion"] as? String ?? ""] ?? "finished") : "running"
            runs.append(Run(project: f.project, workflow: r["workflowName"] as? String ?? "", branch: r["headBranch"] as? String ?? "", state: state, url: url))
        }
        lock.withLock { latest = runs }
        publish(BuildsProvider.widget(runs))
    }
    public func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        timer = after(0, repeating: 60) { [weak self] in self?.refresh(publish) }
    }
    public func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        let runs = lock.withLock { latest }
        guard let run = runs.first(where: { $0.state == "failed" }) ?? runs.first(where: { $0.state == "running" }) ?? runs.first,
              let url = URL(string: run.url), url.scheme == "https" else { return done("No build to open") }
        open(url)
        done(nil)
    }
    public func stop() { timer?.cancel() }
}

// MARK: Home Assistant

/// Shows and controls only the entities the user lists, over the authenticated WebSocket API.
public final class HomeProvider: NSObject, Provider {
    public let id = "home"
    private let settings: Config.Home, token: String
    private let queue = DispatchQueue(label: "deskbar.home")
    private var socket: URLSessionWebSocketTask?
    private var publish: (Widget) -> Void = { _ in }
    private var states: [String: JSON] = [:]
    private var pending: [(entity: String, done: (String?) -> Void)] = []
    private var results: [Int: (String?) -> Void] = [:]
    private var next = 1, delay = 1.0, stopped = false, statesRequest = 0

    public init(_ settings: Config.Home, token: String) { self.settings = settings; self.token = token }

    static func socketURL(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), let scheme = parts.scheme, ["http", "https"].contains(scheme), parts.host != nil else { return nil }
        parts.scheme = scheme == "https" ? "wss" : "ws"
        parts.path = "/api/websocket"
        return parts.url
    }

    /// Only these kinds can be controlled. Locks, alarms and covers are display only.
    static func widget(_ entity: String, _ state: JSON?, main: Bool) -> Widget {
        let domain = String(entity.prefix { $0 != "." }), attributes = state?["attributes"] as? JSON ?? [:]
        let value = state?["state"] as? String ?? "unavailable"
        let title = attributes["friendly_name"] as? String ?? entity
        let id = main ? "home" : "ha." + entity
        guard value != "unavailable", value != "unknown" else {
            var w = Widget(id, .metric, icon: "home", title: title, value: "Unavailable", detail: "Home Assistant")
            w.status = .unavailable
            return w
        }
        switch domain {
        case "light", "switch", "fan", "input_boolean":
            let on = value == "on"
            var w = Widget(id, .toggle, icon: domain == "light" ? "light" : "power", color: on ? "orange" : "", title: title, value: on ? "On" : "Off", detail: "Tap to turn \(on ? "off" : "on")")
            w.actions = [.init("toggle", on ? "Turn off" : "Turn on", style: "primary")]
            return w
        case "scene", "script":
            var w = Widget(id, .toggle, icon: "home", color: "purple", title: domain == "scene" ? "Scene" : "Script", value: title, detail: "Tap to run")
            w.actions = [.init("run", "Run", style: "primary")]
            return w
        case "climate":
            let target = (attributes["temperature"] as? NSNumber)?.doubleValue, current = (attributes["current_temperature"] as? NSNumber)?.doubleValue
            var w = Widget(id, .stepper, icon: "climate", color: "green", title: title, value: target.map { String(format: "%g°", $0) } ?? value,
                           detail: current.map { String(format: "Now %g°", $0) } ?? value)
            if target != nil { w.actions = [.init("down", "Cooler", style: "minus"), .init("up", "Warmer", style: "plus")] }
            return w
        case "sensor", "binary_sensor", "weather", "person", "lock", "cover", "alarm_control_panel", "device_tracker":
            let unit = attributes["unit_of_measurement"] as? String ?? ""
            return Widget(id, .metric, icon: domain == "weather" ? "weather" : "home", color: "blue", title: title, value: value.replacingOccurrences(of: "_", with: " ").capitalizedFirst + (unit.isEmpty ? "" : " " + unit), detail: "")
        default:
            var w = Widget(id, .metric, icon: "home", title: title, value: "Not supported", detail: domain)
            w.status = .unavailable
            return w
        }
    }

    /// The call for an action, within the limits the thermostat reports.
    static func call(_ entity: String, _ action: String, _ state: JSON?) -> JSON? {
        let domain = String(entity.prefix { $0 != "." }), target: JSON = ["entity_id": entity]
        switch (domain, action) {
        case ("light", "toggle"), ("switch", "toggle"), ("fan", "toggle"), ("input_boolean", "toggle"):
            return ["domain": domain, "service": state?["state"] as? String == "on" ? "turn_off" : "turn_on", "target": target]
        case ("scene", "run"), ("script", "run"):
            return ["domain": domain, "service": "turn_on", "target": target]
        case ("climate", "up"), ("climate", "down"):
            let a = state?["attributes"] as? JSON ?? [:]
            func number(_ key: String) -> Double? { (a[key] as? NSNumber)?.doubleValue }
            guard let now = number("temperature") else { return nil }
            let wanted = now + (action == "up" ? 1 : -1) * (number("target_temp_step") ?? 0.5)
            let limited = min(max(wanted, number("min_temp") ?? 7), number("max_temp") ?? 30)
            return limited == now ? nil : ["domain": domain, "service": "set_temperature", "target": target, "service_data": ["temperature": limited]]
        default: return nil
        }
    }

    public func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        queue.async { self.publish = publish; self.show(); self.connect() }
    }
    public func stop() { queue.async { self.stopped = true; self.publish = { _ in }; self.socket?.cancel(with: .goingAway, reason: nil) } }

    private func show(_ only: String? = nil) {
        for (n, entity) in settings.entities.prefix(12).enumerated() where only == nil || only == entity {
            publish(HomeProvider.widget(entity, states[entity], main: n == 0))
        }
    }

    private func connect() {
        guard !stopped, let url = HomeProvider.socketURL(settings.url) else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 32 << 20
        socket = task
        task.resume()
        listen(task)
    }
    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.socket === task, !self.stopped else { return }
                switch result {
                case .failure: self.lost()
                case .success(let message):
                    if case .string(let text) = message, let json = decodeObject(Data(text.utf8)) { self.handle(json) }
                    self.listen(task)
                }
            }
        }
    }
    private func lost() {
        socket = nil
        states = [:]
        for p in pending { p.done("Home Assistant disconnected") }
        pending = []; results = [:]
        show()
        queue.asyncAfter(deadline: .now() + delay * Double.random(in: 0.8...1.2)) { [weak self] in self?.connect() }
        delay = min(delay * 2, 30)
    }
    private func send(_ json: JSON) {
        guard let text = String(data: encodeLine(json), encoding: .utf8) else { return }
        socket?.send(.string(text)) { _ in }
    }
    @discardableResult private func request(_ json: JSON) -> Int {
        defer { next += 1 }
        send(json.merging(["id": next]) { $1 })
        return next
    }
    private func handle(_ m: JSON) {
        switch m["type"] as? String {
        case "auth_required": next = 1; send(["type": "auth", "access_token": token])
        case "auth_invalid": delay = 30; socket?.cancel(with: .goingAway, reason: nil)
        case "auth_ok":
            delay = 1
            request(["type": "subscribe_events", "event_type": "state_changed"])
            statesRequest = request(["type": "get_states"])
        case "result":
            guard let id = m["id"] as? Int else { return }
            if id == statesRequest, let all = m["result"] as? [JSON] {
                for s in all { if let e = s["entity_id"] as? String, settings.entities.contains(e) { states[e] = s } }
                show()
            } else { results.removeValue(forKey: id)?(m["success"] as? Bool == true ? nil : "Home Assistant refused") }
        case "event":
            guard let data = (m["event"] as? JSON)?["data"] as? JSON, let entity = data["entity_id"] as? String,
                  settings.entities.contains(entity) else { return }
            states[entity] = data["new_state"] as? JSON
            show(entity)
            // Success means the device itself reported the change.
            pending.removeAll { p in if p.entity == entity { p.done(nil) }; return p.entity == entity }
        default: break
        }
    }
    public func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        queue.async { [self] in
            let entity = widget == "home" ? settings.entities.first ?? "" : String(widget.dropFirst(3))
            guard settings.entities.contains(entity), socket != nil else { return done("Home Assistant is offline") }
            guard let call = HomeProvider.call(entity, action, states[entity]) else { return done("Already at its limit") }
            let number = request(call.merging(["type": "call_service"]) { $1 })
            // A scene has no state of its own, so acceptance is all there is to confirm.
            if action == "run" { results[number] = done; return }
            pending.append((entity, done))
            results[number] = { [weak self] problem in
                guard let problem else { return }  // Accepted: now wait for the entity to report it.
                self?.pending.removeAll { $0.entity == entity }
                done(problem)
            }
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
