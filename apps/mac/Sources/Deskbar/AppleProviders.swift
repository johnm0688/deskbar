import AppKit
import DeskbarCore
import EventKit

/// Upcoming events from Apple Calendar. Never changes a calendar.
final class CalendarProvider: Provider {
    let id = "calendar"
    private let settings: Config.Calendar, store = EKEventStore(), queue = DispatchQueue(label: "deskbar.calendar")
    private var timer: DispatchSourceTimer?, observer: NSObjectProtocol?, link: URL?
    private var publish: (Widget) -> Void = { _ in }
    init(_ settings: Config.Calendar) { self.settings = settings }

    static func calendars() -> [(id: String, name: String)] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        return EKEventStore().calendars(for: .event).map { ($0.calendarIdentifier, $0.title) }.sorted { $0.name < $1.name }
    }

    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        self.publish = publish
        store.requestFullAccessToEvents { [weak self] granted, _ in
            guard let self else { return }
            guard granted else {
                var w = Widget("calendar", .event, icon: "calendar", title: "Calendar", value: "No access", detail: "Allow it in System Settings")
                w.status = .unavailable
                publish(w)
                return
            }
            self.queue.async {
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: 20)
                timer.setEventHandler { [weak self] in self?.refresh() }
                timer.resume()
                self.timer = timer
            }
            self.observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: self.store, queue: nil) { [weak self] _ in
                self?.queue.async { self?.refresh() }
            }
        }
    }
    func stop() { queue.async { self.timer?.cancel(); self.publish = { _ in } }; observer.map(NotificationCenter.default.removeObserver) }

    private func refresh() {
        let now = Date(), end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        let shown = store.calendars(for: .event).filter { !settings.hidden.contains($0.calendarIdentifier) }
        let events = shown.isEmpty ? [] : store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: shown))
            .filter { e in
                e.status != .canceled && e.endDate > now && !(e.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            }.sorted { ($0.isAllDay ? 1 : 0, $0.startDate) < ($1.isAllDay ? 1 : 0, $1.startDate) }
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        func name(_ e: EKEvent) -> String { settings.busyOnly ? "Busy" : (e.title ?? "Untitled") }
        guard let first = events.first else {
            link = nil
            publish(Widget("calendar", .event, icon: "calendar", color: "purple", title: "Today", value: "Nothing else", detail: "The rest of the day is free"))
            return
        }
        let minutes = Int(first.startDate.timeIntervalSince(now) / 60) + 1
        let soon = !first.isAllDay && first.startDate > now && minutes <= settings.remindMinutes
        var w = Widget("calendar", .event, icon: "calendar", color: soon ? "orange" : "purple",
                       title: first.isAllDay ? "All day" : first.startDate <= now ? "Now" : minutes < 60 ? "In \(minutes) min" : "At " + time.string(from: first.startDate),
                       value: name(first), detail: first.isAllDay ? "" : time.string(from: first.startDate) + " – " + time.string(from: first.endDate))
        w.soon = soon
        let clash = events.dropFirst().contains { !$0.isAllDay && !first.isAllDay && $0.startDate < first.endDate }
        if clash { w.detail += " · overlaps" }
        w.items = events.prefix(12).map { .init($0.eventIdentifier ?? "", ($0.isAllDay ? "All day" : time.string(from: $0.startDate)) + "  " + name($0)) }
        link = CalendarProvider.meetingLink(first)
        w.actions = (link == nil ? [] : [.init("join", "Join on Mac", style: "primary")]) + [.init("open", "Open Calendar")]
        publish(w)
    }

    /// Only links to known meeting services, never anything else found in an invitation.
    static func meetingLink(_ event: EKEvent) -> URL? {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first { url in
            guard url.scheme == "https", url.user == nil, let host = url.host?.lowercased() else { return false }
            return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        queue.async { [self] in
            let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal")
            guard let url = action == "join" ? link : calendar else { return done("Nothing to open") }
            done(NSWorkspace.shared.open(url) ? nil : "Could not open it")
        }
    }
}

/// Apple Music or Spotify, whichever is open, through macOS automation. Never launches either.
final class MusicProvider: Provider {
    let id = "music"
    private let queue = DispatchQueue(label: "deskbar.music")
    private var timer: DispatchSourceTimer?, publish: (Widget) -> Void = { _ in }
    private var player = "", artFor = "", art: Data?
    private static let artSize = 72

    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        queue.async {
            self.publish = publish
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 3)
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
            self.timer = timer
        }
    }
    func stop() { queue.async { self.timer?.cancel(); self.publish = { _ in } } }

    private func run(_ source: String) -> NSAppleEventDescriptor? {
        // AppleScript is only safe on the main thread.
        DispatchQueue.main.sync {
            var error: NSDictionary?
            let out = NSAppleScript(source: source)?.executeAndReturnError(&error)
            return error == nil ? out : nil
        }
    }
    private func refresh() {
        let open = ["Spotify": "com.spotify.client", "Music": "com.apple.Music"].filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.value).isEmpty }
        func idle(_ value: String, _ detail: String) {
            player = ""
            publish(Widget("music", .media, icon: "music", color: "green", title: "Music", value: value, detail: detail))
        }
        guard !open.isEmpty else { return idle("Nothing playing", "Open Music or Spotify") }
        var found: (app: String, fields: [String])?
        for app in open.keys.sorted() {
            // Spotify reports milliseconds, Music seconds.
            let script = """
            tell application "\(app)"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (player position as text) & linefeed & (duration of t as text)
            end tell
            """
            guard let lines = run(script)?.stringValue?.components(separatedBy: "\n"), lines.count == 5 else { continue }
            if found == nil || lines[0] == "playing" { found = (app, lines) }
        }
        guard let (app, f) = found else { return idle("Nothing playing", open.keys.sorted().joined(separator: ", ")) }
        player = app
        func seconds(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
        let position = seconds(f[3]), length = seconds(f[4]) / (app == "Spotify" ? 1000 : 1), playing = f[0] == "playing"
        var w = Widget("music", .media, icon: "music", color: "green", title: f[2].isEmpty ? app : f[2], value: f[1],
                       detail: playing && length > 0 ? clock(position) + " of " + clock(length) : "Paused")
        if length > 0 { w.progress = position / length }
        w.actions = [.init("previous", "Previous"), .init("playpause", playing ? "Pause" : "Play", style: "primary"), .init("next", "Next"), .init("open", "Open \(app)")]
        if artFor != f[1] + f[2] {
            artFor = f[1] + f[2]
            art = app == "Music" ? run("tell application \"Music\" to get data of artwork 1 of current track").flatMap { MusicProvider.thumbnail($0.data) } : nil
        }
        w.art = art
        w.artSize = art == nil ? 0 : MusicProvider.artSize
        publish(w)
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard let source = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let n = artSize
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(source, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        var out = Data(capacity: n * n * 2)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let c = UInt16(pixels[i] >> 3) << 11 | UInt16(pixels[i + 1] >> 2) << 5 | UInt16(pixels[i + 2] >> 3)
            out.append(UInt8(c & 255)); out.append(UInt8(c >> 8))
        }
        return out
    }
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        queue.async { [self] in
            if action == "open", !player.isEmpty {
                let bundle = player == "Spotify" ? "com.spotify.client" : "com.apple.Music"
                return done(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate() == true ? nil : "Could not open it")
            }
            let commands = ["previous": "previous track", "playpause": "playpause", "next": "next track"]
            guard !player.isEmpty, let command = commands[action] else { return done("Nothing is playing") }
            done(run("tell application \"\(player)\" to \(command)") == nil ? "\(player) did not respond" : nil)
            refresh()
        }
    }
}
