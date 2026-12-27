import Foundation

/// JSON that keeps key order and number spelling, so edits to someone's settings stay minimal.
indirect enum Ordered: Equatable {
    case object([(String, Ordered)]), array([Ordered]), string(String), raw(String)

    static func == (a: Ordered, b: Ordered) -> Bool { a.text() == b.text() }

    static func parse(_ text: String) -> Ordered? {
        // Foundation checks the syntax. The scanner below can then stay simple.
        guard let data = text.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil else { return nil }
        var scanner = Scan(bytes: Array(data))
        return scanner.value()
    }
    private struct Scan {
        let bytes: [UInt8]
        var at = 0
        mutating func space() { while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 } }
        mutating func string() -> String? {
            let start = at
            at += 1
            while at < bytes.count, bytes[at] != 0x22 { at += bytes[at] == 0x5C ? 2 : 1 }
            guard at < bytes.count else { return nil }
            at += 1
            return (try? JSONSerialization.jsonObject(with: Data(bytes[start..<at]), options: .fragmentsAllowed)) as? String
        }
        mutating func value() -> Ordered? {
            space()
            guard at < bytes.count else { return nil }
            defer { space() }
            switch bytes[at] {
            case 0x7B:
                at += 1; space()
                var out: [(String, Ordered)] = []
                while at < bytes.count, bytes[at] != 0x7D {
                    guard let key = string() else { return nil }
                    space(); at += 1
                    guard let v = value() else { return nil }
                    out.append((key, v))
                    if at < bytes.count, bytes[at] == 0x2C { at += 1; space() }
                }
                at += 1
                return .object(out)
            case 0x5B:
                at += 1; space()
                var out: [Ordered] = []
                while at < bytes.count, bytes[at] != 0x5D {
                    guard let v = value() else { return nil }
                    out.append(v)
                    if at < bytes.count, bytes[at] == 0x2C { at += 1; space() }
                }
                at += 1
                return .array(out)
            case 0x22: return string().map(Ordered.string)
            default:
                let start = at
                while at < bytes.count, ![0x2C, 0x7D, 0x5D, 0x20, 0x0A, 0x0D, 0x09].contains(bytes[at]) { at += 1 }
                return .raw(String(decoding: bytes[start..<at], as: UTF8.self))
            }
        }
    }

    func text(_ indent: String = "") -> String {
        func quote(_ s: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        let inner = indent + "  "
        switch self {
        case .raw(let s): return s
        case .string(let s): return quote(s)
        case .array(let items):
            return items.isEmpty ? "[]" : "[\n" + items.map { inner + $0.text(inner) }.joined(separator: ",\n") + "\n\(indent)]"
        case .object(let items):
            return items.isEmpty ? "{}" : "{\n" + items.map { inner + quote($0.0) + ": " + $0.1.text(inner) }.joined(separator: ",\n") + "\n\(indent)}"
        }
    }

    subscript(key: String) -> Ordered? {
        get { if case .object(let items) = self { return items.first { $0.0 == key }?.1 }; return nil }
        set {
            guard case .object(var items) = self else { return }
            if let i = items.firstIndex(where: { $0.0 == key }) {
                if let newValue { items[i].1 = newValue } else { items.remove(at: i) }
            } else if let newValue { items.append((key, newValue)) }
            self = .object(items)
        }
    }
    var list: [Ordered]? { if case .array(let a) = self { return a }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
}

/// Adds or removes Deskbar's hooks in one agent's settings file, leaving everything else alone.
/// Nothing is written until `apply`, so the exact change can be shown first.
public struct HookInstaller {
    public enum Agent: String, CaseIterable, Identifiable {
        case claude, codex
        public var id: String { rawValue }
        public var name: String { self == .claude ? "Claude Code" : "Codex" }
        public var file: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser, env = ProcessInfo.processInfo.environment
            switch self {
            case .claude: return (env["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")).appendingPathComponent("settings.json")
            case .codex: return (env["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")).appendingPathComponent("hooks.json")
            }
        }
        var events: [String] {
            let shared = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "SessionEnd", "Interrupt"]
            return self == .codex ? shared : shared + ["PostToolUseFailure", "PermissionDenied", "Notification", "StopFailure"]
        }
        func timeout(_ event: String) -> Int {
            // Requests wait up to 45 seconds. Codex allows at most 3 for the closing events.
            if event == "PermissionRequest" || (event == "PreToolUse" && self == .claude) { return 60 }
            return ["SessionEnd", "Interrupt"].contains(event) ? 3 : 5
        }
    }
    public enum State { case installed, needsRepair, missing, unreadable }
    public struct Change {
        public let file: URL, before: String?, after: String
        public var isEmpty: Bool { before.flatMap(Ordered.parse) == Ordered.parse(after) }
        /// Changed lines with a little context.
        public var diff: String {
            let old = (before.flatMap(Ordered.parse)?.text() ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let new = after.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var lines = old.map { "  " + $0 }
            var out = [String](), removed = Set<Int>(), added = [Int: String]()
            for change in new.difference(from: old) {
                switch change {
                case .remove(let at, _, _): removed.insert(at)
                case .insert(let at, let text, _): added[at] = text
                }
            }
            var i = 0, j = 0
            lines = []
            while i < old.count || j < new.count {
                if i < old.count, removed.contains(i) { lines.append("- " + old[i]); i += 1 }
                else if j < new.count, let text = added[j] { lines.append("+ " + text); j += 1 }
                else { if i < old.count { lines.append("  " + old[i]) }; i += 1; j += 1 }
            }
            for (n, line) in lines.enumerated() {
                let near = lines[max(0, n - 2)...min(lines.count - 1, n + 2)]
                if near.contains(where: { !$0.hasPrefix("  ") }) { out.append(line) } else if out.last != "  ⋯" { out.append("  ⋯") }
            }
            return out.joined(separator: "\n")
        }
    }
    public enum Problem: Error { case unreadable, changedMeanwhile, write }

    public let agent: Agent, file: URL, helper: String
    public init(_ agent: Agent, helper: String, file: URL? = nil) { self.agent = agent; self.helper = helper; self.file = file ?? agent.file }

    private var command: String { "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "' " + agent.rawValue }
    private static func ours(_ handler: Ordered) -> Bool {
        (handler["command"]?.string ?? "").range(of: #"/Contents/Helpers/deskbar-hook'? *(claude|codex)?$"#, options: .regularExpression) != nil
    }
    private func read() -> String? { try? String(contentsOf: file, encoding: .utf8) }

    public func state() -> State {
        guard let text = read() else { return FileManager.default.fileExists(atPath: file.path) ? .unreadable : .missing }
        guard let settings = Ordered.parse(text), case .object = settings else { return .unreadable }
        if Self.stripped(settings) == settings { return .missing }
        // Other tools may have added hooks after ours, so look for each entry rather than compare order.
        let complete = agent.events.allSatisfy { event in
            let mine = (settings["hooks"]?[event]?.list ?? []).flatMap { $0["hooks"]?.list ?? [] }.filter(Self.ours)
            return mine == [handler(event)]
        }
        return complete ? .installed : .needsRepair
    }

    private static func stripped(_ settings: Ordered) -> Ordered {
        guard case .object(let events)? = settings["hooks"] else { return settings }
        var kept: [(String, Ordered)] = [], changed = false
        for (event, value) in events {
            guard let groups = value.list else { kept.append((event, value)); continue }
            var rest: [Ordered] = []
            for var group in groups {
                guard let handlers = group["hooks"]?.list else { rest.append(group); continue }
                let others = handlers.filter { !ours($0) }
                if others.count != handlers.count { changed = true; if others.isEmpty { continue }; group["hooks"] = .array(others) }
                rest.append(group)
            }
            if !rest.isEmpty || groups.isEmpty { kept.append((event, .array(rest))) }
        }
        guard changed else { return settings }
        var out = settings
        out["hooks"] = kept.isEmpty ? nil : .object(kept)
        return out
    }

    private func handler(_ event: String) -> Ordered {
        .object([("type", .string("command")), ("command", .string(command)), ("timeout", .raw(String(agent.timeout(event))))])
    }

    private func installed(_ settings: Ordered) -> Ordered {
        var out = Self.stripped(settings)
        if out["hooks"] == nil { out["hooks"] = .object([]) }
        var hooks = out["hooks"]!
        for event in agent.events {
            hooks[event] = .array((hooks[event]?.list ?? []) + [.object([("hooks", .array([handler(event)]))])])
        }
        out["hooks"] = hooks
        return out
    }

    /// What installing (or removing) would change.
    public func plan(install: Bool) throws -> Change {
        let before = read()
        if before == nil, FileManager.default.fileExists(atPath: file.path) { throw Problem.unreadable }
        guard let settings = Ordered.parse(before ?? "{}"), case .object = settings else { throw Problem.unreadable }
        return Change(file: file, before: before, after: (install ? installed(settings) : Self.stripped(settings)).text() + "\n")
    }

    /// Writes a reviewed change after saving a backup. Refuses if the file changed since the review.
    @discardableResult
    public func apply(_ change: Change) throws -> URL? {
        guard read() == change.before else { throw Problem.changedMeanwhile }
        guard !change.isEmpty else { return nil }
        // Follow links, so a settings file kept elsewhere stays there.
        let target = file.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var backup: URL?
        if let before = change.before {
            let format = DateFormatter()
            format.dateFormat = "yyyyMMdd-HHmmss"
            let url = target.appendingPathExtension("deskbar-backup-" + format.string(from: Date()))
            writePrivate(Data(before.utf8), to: url)
            guard (try? String(contentsOf: url, encoding: .utf8)) == before else { throw Problem.write }
            backup = url
        }
        writePrivate(Data(change.after.utf8), to: target)
        guard read() == change.after else { throw Problem.write }
        return backup
    }
}
