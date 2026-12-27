import Foundation

/// Connects hooks, displays and providers. Everything runs on `queue`.
public final class Server {
    public let engine: Engine
    public let queue = DispatchQueue(label: "deskbar.server")
    public let secrets: SecretStore
    public private(set) var config: Config
    public private(set) var widgets: [String: Widget] = [:]
    public private(set) var peers: [Peer] = []
    public private(set) var focus = FocusTimer()
    public private(set) var log: [String] = []
    public var onUpdate: () -> Void = {}
    public var onFocusFinished: () -> Void = {}

    private var sources: [DispatchSourceRead] = []
    private var hooks: [ObjectIdentifier: Connection] = [:]
    private var waiting: [ObjectIdentifier: Wire] = [:]   // displays that have not said hello
    private var listeners: [String: DeviceListener] = [:]
    private var providers: [String: Provider] = [:]
    private var owners: [String: String] = [:]            // widget to provider
    private var transfer: FirmwareTransfer?
    private var timer: DispatchSourceTimer?
    private let configURL: URL?, loopbackOnly: Bool

    public init(engine: Engine, config url: URL? = nil, secrets: SecretStore, loopbackOnly: Bool = false) {
        self.engine = engine
        self.secrets = secrets
        self.loopbackOnly = loopbackOnly
        configURL = url
        config = url.map(Config.load) ?? Config()
        engine.historyHours = config.historyHours
        engine.onChange = { [weak self] in self?.broadcast() }
    }

    public func start() throws {
        let dir = Paths.directory.path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        chmod(dir, 0o700)
        for path in [Paths.hookSocket, Paths.displaySocket] {
            if let fd = connectSocket(path) { close(fd); throw SocketError.alreadyRunning }
        }
        try listen(Paths.hookSocket) { [weak self] in self?.acceptHook($0) }
        try listen(Paths.displaySocket) { [weak self] in
            guard let self else { return }
            let connection = Connection(fd: $0, queue: self.queue, limit: Peer.maxFrame)
            self.accept(connection, device: nil)
            connection.start()
        }
        queue.sync { for device in config.devices { open(device) } }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        engine.tick()
        let now = monotonicNow()
        for peer in peers {
            // Paired displays report every two seconds. Silence means the link is gone.
            if peer.paired, now - peer.heard > 6 { note("\(peer.id) went quiet"); peer.wire.close() } else { peer.send("ping") }
        }
        if focus.started != nil, focus.left(now) == 0 {
            focus.remaining = 0
            focus.started = nil
            focus.changed = now
            onFocusFinished()
            sendFocus()
        }
        if let t = transfer, t.expired(now) { transfer = nil; t.end("The display stopped responding.") }
    }

    public func note(_ text: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        log.append("\(stamp) \(text)")
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    // MARK: Settings

    public func change(_ edit: (inout Config) -> Void) {
        let old = config
        edit(&config)
        if let problem = config.layout.problem() { note("Layout not saved: \(problem)"); config.layout = old.layout }
        for (id, layout) in config.deviceLayouts where layout.problem() != nil { config.deviceLayouts[id] = old.deviceLayouts[id] }
        guard config != old else { return }
        // Displays keep the highest revision they accepted, so numbers only go up.
        func bump(_ new: inout Layout, _ previous: Layout?) {
            if previous.map({ $0.pages != new.pages }) ?? true { new.revision = max(new.revision, previous?.revision ?? 0) + 1 }
        }
        bump(&config.layout, old.layout)
        for id in config.deviceLayouts.keys { bump(&config.deviceLayouts[id]!, old.deviceLayouts[id]) }
        if let configURL { config.save(configURL) }
        engine.historyHours = config.historyHours
        follow()
        for peer in peers {
            if config.layout(for: peer.id) != old.layout(for: peer.id) { sendLayout(peer) }
            if config.display != old.display { sendSettings(peer) }
        }
        onUpdate()
    }

    // MARK: Devices

    private func open(_ device: PairedDevice) {
        listeners.removeValue(forKey: device.id)?.stop()
        guard let key = secrets.get("device-" + device.id), key.count == 32 else { note("No key for \(device.id). Pair it again."); return }
        do {
            listeners[device.id] = try DeviceListener(device: device, key: key, queue: queue, loopbackOnly: loopbackOnly) { [weak self] wire in
                self?.accept(wire, device: device.id)
            }
        } catch { note("Could not listen for \(device.id): \(error)") }
    }

    /// Saves a newly paired display. Pairing the same one again replaces its key.
    public func add(_ device: PairedDevice, key: Data) {
        drop(device.id)
        secrets.set("device-" + device.id, key)
        change { c in c.devices.removeAll { $0.id == device.id }; c.devices.append(device) }
        open(device)
        note("Paired \(device.id)")
    }

    /// The key is deleted, so the display cannot connect again until it is paired by USB.
    public func revoke(_ id: String) {
        drop(id)
        secrets.set("device-" + id, nil)
        change { c in c.devices.removeAll { $0.id == id }; c.deviceLayouts[id] = nil }
        note("Revoked \(id)")
    }
    private func drop(_ id: String) {
        listeners.removeValue(forKey: id)?.stop()
        peers.filter { $0.id == id && $0.paired }.forEach { $0.wire.close() }
    }

    public func freePort() -> Int {
        let used = Set(config.devices.map(\.port))
        return (47000...47999).filter { !used.contains($0) }.randomElement() ?? 47000
    }

    public func update(_ id: String, with image: FirmwareImage, report: @escaping (Double, String?) -> Void) {
        guard transfer == nil else { report(0, "Another update is running."); return }
        guard let peer = peers.first(where: { $0.id == id }) else { report(0, "The display is not connected."); return }
        guard peer.info["board"] as? String == image.board else {
            report(0, "This firmware is for \(image.board), not \(peer.info["board"] as? String ?? "this display").")
            return
        }
        let t = FirmwareTransfer(image, device: id, now: monotonicNow(), report: report)
        transfer = t
        t.begin(peer)
    }

    // MARK: Displays

    func accept(_ wire: Wire, device: String?) {
        let id = ObjectIdentifier(wire)
        waiting[id] = wire
        var peer: Peer?
        wire.onClose = { [weak self] in
            guard let self else { return }
            self.waiting[id] = nil
            guard let gone = peer, let index = self.peers.firstIndex(where: { $0 === gone }) else { return }
            self.peers.remove(at: index)
            self.engine.displays = self.peers.count
            self.engine.displayLost()
            if self.transfer?.device == gone.id { self.transfer?.end("The display disconnected."); self.transfer = nil }
            self.note("\(gone.id) disconnected")
            self.onUpdate()
        }
        wire.onMessage = { [weak self, weak wire] data in
            guard let self, let wire else { return }
            guard data.count <= Peer.maxFrame, let message = decodeObject(data) else { wire.close(); return }
            let first = peer == nil
            // The simulator is local to this user. A paired display is known by its key, not by what it claims.
            let current = peer ?? Peer(id: device ?? "simulator", paired: device != nil, wire: wire, now: monotonicNow())
            switch current.check(message) {
            case .invalid: self.note("\(current.id) sent an invalid message"); wire.close(); return
            case .duplicate: return
            case .ok: break
            }
            current.heard = monotonicNow()
            if first {
                guard message["type"] as? String == "hello" else { wire.close(); return }
                peer = current
                self.waiting[id] = nil
                // A reconnecting display may arrive before its old link times out.
                self.peers.filter { $0.paired && $0.id == current.id }.forEach { $0.wire.close() }
                self.welcome(current, message)
            } else {
                self.receive(message, current)
            }
        }
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.waiting.removeValue(forKey: id)?.close() }
    }

    private func welcome(_ peer: Peer, _ hello: JSON) {
        peer.info = hello.filter { ["name", "board", "firmware", "width", "height", "dpi", "layout_revision"].contains($0.key) }
        peers.append(peer)
        engine.displays = peers.count
        note("\(peer.id) connected")
        let zone = TimeZone.current
        peer.send("time", ["epoch_ms": Int(Date().timeIntervalSince1970 * 1000), "offset_s": zone.secondsFromGMT()])
        sendLayout(peer)
        sendSettings(peer)
        peer.send("focus", focus.fields(monotonicNow()))
        for widget in widgets.values.sorted(by: { $0.id < $1.id }) { send(widget, to: peer, art: true) }
        // Last, because this is what enables the controls.
        peer.send("snapshot", engine.snapshot())
        onUpdate()
    }

    private func receive(_ message: JSON, _ peer: Peer) {
        switch message["type"] as? String {
        case "decision":
            guard let request = message["request"] as? String, let choice = message["choice"] as? String else { return }
            let refusal = engine.decide(request: request, choice: choice)
            peer.send("receipt", ["request": request, "accepted": refusal == nil, "reason": refusal ?? ""])
        case "action":
            act(message, peer)
        case "focus":
            if focus.merge(message, monotonicNow()) { sendFocus(except: peer) }
        case "settings":
            change { $0.display.merge(message) }
        case "open_mac":
            if !engine.locked { engine.onReviewOnMac((message["session"] as? String).flatMap { engine.sessions[$0] }) }
        case "history_clear":
            engine.clearHistory()
        case "resync":
            for widget in widgets.values { send(widget, to: peer, art: true) }
            peer.send("snapshot", engine.snapshot())
        case "layout_ack":
            peer.layoutProblem = message["ok"] as? Bool == true ? "" : message["reason"] as? String ?? "Rejected"
            if !peer.layoutProblem.isEmpty { note("\(peer.id) kept its old layout: \(peer.layoutProblem)") }
            onUpdate()
        case "ota_ack":
            if let t = transfer, t.device == peer.id, !t.acknowledge(message, peer, now: monotonicNow()) { transfer = nil }
        case "status":
            for key in ["free_memory", "network"] { if let value = message[key] { peer.info[key] = value } }
        default: break
        }
    }

    private func act(_ message: JSON, _ peer: Peer) {
        guard let ref = message["ref"] as? Int, let id = message["widget"] as? String,
              let action = message["action"] as? String else { return }
        let item = message["item"] as? String ?? ""
        var answered = false
        func answer(_ problem: String?) {
            guard !answered else { return }
            answered = true
            peer.send("result", ["ref": ref, "ok": problem == nil, "reason": (problem ?? "").clipped(60)])
        }
        guard !engine.locked else { return answer("The Mac is locked") }
        // Only what is on offer right now.
        guard let widget = widgets[id], let provider = owners[id].flatMap({ providers[$0] }),
              widget.actions.contains(where: { $0.id == action })
                || (action == "toggle_item" && widget.kind == .list && widget.items.contains { $0.id == item }) else {
            return answer("No longer available")
        }
        provider.perform(widget: id, action: action, item: item) { [weak self] problem in self?.queue.async { answer(problem) } }
        queue.asyncAfter(deadline: .now() + 4.5) { answer("Not confirmed") }
    }

    private func sendLayout(_ peer: Peer) {
        let layout = config.layout(for: peer.id)
        let pages: [JSON] = layout.pages.map { p in
            ["name": p.name, "tiles": p.tiles.map { ["widget": $0.widget, "span": $0.span] as JSON }]
        }
        peer.send("layout", ["revision": layout.revision, "pages": pages])
    }
    private func sendSettings(_ peer: Peer) {
        if let json = (try? JSONEncoder().encode(config.display)).flatMap(decodeObject) { peer.send("settings", json) }
    }
    private func sendFocus(except: Peer? = nil) {
        let fields = focus.fields(monotonicNow())
        for peer in peers where peer !== except { peer.send("focus", fields) }
    }
    private func send(_ widget: Widget, to peer: Peer, art: Bool) {
        var fields = engine.locked ? Server.concealed(widget) : widget.fields
        fields["keep_art"] = !art && !engine.locked
        if !peer.send("widget", fields) { note("Widget \(widget.id) is too large to send") }
        if art, !engine.locked, let data = widget.art, data.count == widget.artSize * widget.artSize * 2 {
            peer.send("art", ["widget": widget.id, "width": widget.artSize, "height": widget.artSize, "data": data.base64EncodedString()])
        }
    }
    private static func concealed(_ widget: Widget) -> JSON {
        // Weather is not personal. Everything else waits for the Mac to be unlocked.
        if widget.id == "weather" { return widget.fields }
        var hidden = Widget(widget.id, .metric, icon: widget.icon, title: "Private", value: "Mac locked")
        hidden.status = .unavailable
        return hidden.fields
    }

    /// Sessions and personal widgets disappear from displays until the Mac is unlocked.
    public func setLocked(_ locked: Bool) {
        let hide = locked && config.hideWhenLocked
        guard hide != engine.locked else { return }
        engine.locked = hide
        for peer in peers { for widget in widgets.values { send(widget, to: peer, art: true) } }
    }

    private var broadcastPlanned = false
    /// Combines a burst of events into one message.
    private func broadcast() {
        guard !broadcastPlanned else { return }
        broadcastPlanned = true
        queue.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            self.broadcastPlanned = false
            if !self.peers.isEmpty {
                let fields = self.engine.snapshot()
                for peer in self.peers where !peer.send("snapshot", fields) { self.note("Snapshot too large") }
            }
            self.onUpdate()
        }
    }

    // MARK: Following

    /// The app in front on the Mac.
    public var frontApp = "" { didSet { if frontApp != oldValue { follow() } } }
    private var shown: String?
    /// Asks displays to turn to a widget. They decline while someone is using them.
    private func follow() {
        let target = config.follow.target(app: frontApp, inCall: widgets["call"] != nil, meetingSoon: widgets["calendar"]?.soon == true)
        guard target != shown else { return }
        shown = target
        for peer in peers { peer.send("show", ["widget": target ?? ""]) }
    }

    // MARK: Providers

    public func add(_ provider: Provider) {
        remove(provider: provider.id)
        providers[provider.id] = provider
        let owner = provider.id
        provider.start({ [weak self, weak provider] widget in
            self?.queue.async { if let provider { self?.publish(widget, from: provider) } }
        }, remove: { [weak self] id in
            self?.queue.async { if self?.owners[id] == owner { self?.removeWidget(id) } }
        })
    }
    public func remove(provider id: String) {
        guard let provider = providers.removeValue(forKey: id) else { return }
        provider.stop()
        for (widget, owner) in owners where owner == id { removeWidget(widget) }
    }
    private func publish(_ widget: Widget, from provider: Provider) {
        // Each widget has one owner. Late messages from a replaced provider are ignored.
        guard providers[provider.id] === provider, owners[widget.id] ?? provider.id == provider.id,
              widgets[widget.id] != nil || widgets.count < 32 else { return }
        owners[widget.id] = provider.id
        let old = widgets[widget.id]
        guard old != widget else { return }
        widgets[widget.id] = widget
        for peer in peers { send(widget, to: peer, art: old?.art != widget.art) }
        follow()
        onUpdate()
    }
    private func removeWidget(_ id: String) {
        owners[id] = nil
        widgets[id] = nil
        for peer in peers { peer.send("widget_remove", ["widget": id]) }
        follow()
        onUpdate()
    }

    // MARK: Hooks

    private func listen(_ path: String, accept handler: @escaping (Int32) -> Void) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system(errno) }
        unlink(path)
        guard try withAddress(path, { bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0,
              Darwin.listen(fd, 32) == 0 else { throw SocketError.system(errno) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            var uid = uid_t.max, gid = gid_t.max
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); return }
            handler(client)
        }
        source.resume()
        sources.append(source)
    }

    private func acceptHook(_ fd: Int32) {
        let connection = Connection(fd: fd, queue: queue, limit: 4 << 20)
        let id = ObjectIdentifier(connection)
        var request: String?
        hooks[id] = connection
        connection.onClose = { [weak self] in
            self?.hooks[id] = nil
            if let request { self?.engine.cancel(request: request) }
        }
        connection.onMessage = { [weak self, weak connection] line in
            guard let event = decodeObject(line), let self else { connection?.close(); return }
            request = self.engine.handle(event) { data in
                if let data { connection?.send(data) }
                connection?.close()
            }
        }
        connection.start()
    }
}
