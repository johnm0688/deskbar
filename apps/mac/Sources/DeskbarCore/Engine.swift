import Foundation

public enum SessionState: String {
    case idle, working, awaitingDecision = "awaiting_decision", awaitingMac = "awaiting_mac"
    case awaitingReply = "awaiting_reply", denied, finished, failed, interrupted, ended
}

public struct Session {
    public let key: String
    public let provider: String
    public var folder: String
    public var state: SessionState = .idle
    public var activity = "Ready"
    public var detail = ""
    public var tests = ""   // "", "running", "passed" or "failed"
    public var turnStarted: Double?
    public var updated: Double
    public var project = ""
    public var branch = ""
    public var root = ""
    public var host = ""    // bundle ID of the app the agent runs in
    var described = ""   // the folder last looked up
}

public struct Pending {
    public enum Kind: String { case approval, question }
    public let id: String
    public let kind: Kind
    public let session: String
    public let tool: String
    public let input: JSON
    public let toolUseID: String?
    public let folder: String
    public let created: Double
    public let expires: Double
    public let title: String
    public let body: String
    public let options: [String]
    fileprivate let reply: (Data?) -> Void
}

/// Owns sessions and pending decisions. Not thread safe: call it from one queue.
public final class Engine {
    public static let holdSeconds = 45.0   // Must stay below the hook timeout (60 s).
    static let maxPending = 20
    public private(set) var sessions: [String: Session] = [:]
    public private(set) var pending: [Pending] = []
    public private(set) var activity: [(wall: Date, session: String, text: String)] = []
    public let policy: Policy
    public var displays = 0
    public var onChange: () -> Void = {}
    public var onReviewOnMac: (Session?) -> Void = { _ in }
    /// Hides everything and stops replies while the Mac is locked.
    public var locked = false { didSet { if locked && !oldValue { close { _ in true } }; if locked != oldValue { onChange() } } }
    public var historyHours = 24 { didSet { prune() } }
    private let now: () -> Double
    private let inspect: (String) -> Repo
    private var lastPrune = 0.0

    public init(policy: Policy, now: @escaping () -> Double = monotonicNow, inspect: @escaping (String) -> Repo = Repo.inspect) {
        self.inspect = inspect
        self.policy = policy
        self.now = now
    }

    // MARK: Hook events

    /// Handles one event. `reply` is called at most once; nil hands control back to the
    /// native prompt. Returns the request ID when the hook should keep waiting.
    @discardableResult
    public func handle(_ event: JSON, reply: @escaping (Data?) -> Void) -> String? {
        guard let name = event["hook_event_name"] as? String,
              let id = event["session_id"] as? String, !id.isEmpty, id.count <= 200 else {
            reply(nil); return nil
        }
        let provider = event["provider"] as? String == "codex" ? "codex" : "claude"
        let key = "\(provider):local:\(id)"
        let folder = (event["cwd"] as? String) ?? sessions[key]?.folder ?? "Unknown"
        var s = sessions[key] ?? Session(key: key, provider: provider, folder: folder, updated: now())
        s.folder = folder
        // The project is wherever the agent says it is working. The branch can change between turns.
        if s.described != folder || ["SessionStart", "UserPromptSubmit", "Stop"].contains(name) {
            let repo = inspect(folder)
            (s.project, s.branch, s.root, s.described) = (repo.project, repo.branch, repo.root, folder)
        }
        s.updated = now()
        if let host = event["host"] as? String, host.range(of: "^[A-Za-z0-9.-]{3,120}$", options: .regularExpression) != nil { s.host = host }
        let tool = event["tool_name"] as? String ?? ""
        let input = event["tool_input"] as? JSON ?? [:]
        let command = input["command"] as? String ?? ""
        let useID = event["tool_use_id"] as? String
        var waiting: Pending?

        switch name {
        case "SessionStart":
            s.state = .idle; s.activity = "Ready"; s.detail = ""
            log(key, "Session started")
        case "UserPromptSubmit":
            closeAll(session: key)
            s.state = .working; s.activity = "Thinking"; s.detail = ""; s.tests = ""
            s.turnStarted = now()
        case "PreToolUse":
            if s.turnStarted == nil { s.turnStarted = now() }
            s.state = .working
            s.activity = Engine.describe(tool, command)
            s.detail = Engine.body(tool, input)
            if tool == "Bash", Commands.isTest(command) { s.tests = "running" }
            if tool == "AskUserQuestion" {
                s.state = .awaitingMac; s.activity = "Has a question"; s.detail = "Answer on the Mac"
                if let question = Engine.question(input) {
                    waiting = make(.question, key, tool, input, useID, folder,
                                   title: question.text, body: "", options: question.options, reply)
                    if waiting != nil { s.state = .awaitingReply; s.detail = question.text }
                }
                log(key, "Asked a question")
            }
        case "PermissionRequest":
            s.state = .awaitingMac
            s.activity = "Needs approval"; s.detail = Engine.body(tool, input)
            if tool != "AskUserQuestion" {
                waiting = make(.approval, key, tool, input, useID, folder,
                               title: Engine.approvalTitle(tool, command),
                               body: Engine.body(tool, input), options: [], reply)
                if waiting != nil { s.state = .awaitingDecision }
                log(key, "Requested approval")
            }
        case "PostToolUse", "PostToolUseFailure":
            // The Mac answered first, or a decision took effect.
            close { $0.session == key && $0.matches(tool: tool, input: input, useID: useID) }
            // Codex reports every finished command the same way, so only an exit code says how it went.
            let exit = event["exit_code"] as? Int
            let failed = name == "PostToolUseFailure" || (exit ?? 0) != 0
            let known = provider == "claude" || exit != nil
            s.state = .working; s.activity = "Thinking"; s.detail = ""
            // A result says nothing about code edited since.
            if ["Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch"].contains(tool) { s.tests = "" }
            if tool == "Bash", Commands.isTest(command) {
                s.tests = !known ? "" : failed ? "failed" : "passed"
                log(key, !known ? "Tests finished" : failed ? "Tests failed" : "Tests passed")
            }
        case "PermissionDenied":
            close { $0.session == key && $0.matches(tool: tool, input: input, useID: useID) }
            s.state = .denied; s.activity = "Request denied"
        case "Notification":
            if event["notification_type"] as? String == "permission_prompt",
               !pending.contains(where: { $0.session == key }) {
                s.state = .awaitingMac; s.activity = "Needs approval"
            }
        case "Stop", "StopFailure", "Interrupt":
            closeAll(session: key)
            if name == "Stop" {
                s.state = s.tests == "failed" ? .failed : .finished
                s.activity = ["passed": "Tests passed", "failed": "Tests failed"][s.tests] ?? "Turn finished"
            } else if name == "Interrupt" {
                s.state = .interrupted; s.activity = "Interrupted"
            } else {
                s.state = .failed; s.activity = "Turn failed"
            }
            s.detail = ""; s.turnStarted = nil
            log(key, s.activity)
        case "SessionEnd":
            closeAll(session: key)
            s.state = .ended; s.activity = "Session ended"; s.detail = ""; s.turnStarted = nil
            log(key, "Session ended")
        default:
            break
        }
        sessions[key] = s
        // Another request in this session may still be waiting on the display.
        refreshWaitingState(key)
        if let waiting {
            pending.append(waiting)
            sessions[key]?.state = waiting.kind == .approval ? .awaitingDecision : .awaitingReply
        } else {
            reply(nil)
        }
        trim()
        onChange()
        return waiting?.id
    }

    private func make(_ kind: Pending.Kind, _ session: String, _ tool: String, _ input: JSON, _ useID: String?,
                      _ folder: String, title: String, body: String, options: [String],
                      _ reply: @escaping (Data?) -> Void) -> Pending? {
        guard displays > 0, !locked, pending.count < Engine.maxPending else { return nil }
        return Pending(id: UUID().uuidString, kind: kind, session: session, tool: tool, input: input,
                       toolUseID: useID, folder: folder, created: now(), expires: now() + Engine.holdSeconds,
                       title: title, body: body, options: options, reply: reply)
    }

    // MARK: Decisions

    /// Returns nil when accepted, otherwise the reason it was refused.
    public func decide(request: String, choice: String) -> String? {
        if locked { return "The Mac is locked" }
        guard let index = pending.firstIndex(where: { $0.id == request }) else { return "No longer waiting" }
        let p = pending[index]
        guard now() < p.expires else { tick(); return "Request expired" }
        var output: JSON?
        var state = SessionState.working
        var label = ""
        switch (p.kind, choice) {
        case (_, "mac"):
            state = .awaitingMac; label = "Review on the Mac"
        case (.approval, "allow"):
            if let reason = policy.blockReason(tool: p.tool, input: p.input, folder: p.folder) { return reason }
            output = ["hookEventName": "PermissionRequest", "decision": ["behavior": "allow"]]
            label = "Allowed from Deskbar"
        case (.approval, "deny"):
            output = ["hookEventName": "PermissionRequest",
                      "decision": ["behavior": "deny", "message": "Denied by the user on Deskbar."]]
            state = .denied; label = "Request denied"
        case (.question, _):
            guard choice.hasPrefix("option:"), let n = Int(choice.dropFirst(7)),
                  p.options.indices.contains(n) else { return "Unknown option" }
            output = ["hookEventName": "PreToolUse", "permissionDecision": "allow",
                      "updatedInput": ["questions": p.input["questions"] ?? [], "answers": [p.title: p.options[n]]]]
            label = "Reply sent"
        default:
            return "Unknown choice"
        }
        pending.remove(at: index)
        sessions[p.session]?.state = state
        sessions[p.session]?.activity = label
        sessions[p.session]?.updated = now()
        log(p.session, label)
        refreshWaitingState(p.session)
        p.reply(output.map { encodeLine(["hookSpecificOutput": $0]) })
        if choice == "mac" { onReviewOnMac(sessions[p.session]) }
        onChange()
        return nil
    }

    /// The hook process went away, so nobody is listening for an answer.
    public func cancel(request: String) {
        guard pending.contains(where: { $0.id == request }) else { return }
        close { $0.id == request }
        onChange()
    }

    /// Hands every open request back, for example before the Mac sleeps.
    public func returnToMac() { close { _ in true }; onChange() }

    /// Called when no display remains connected: hand everything back to the Mac.
    public func displayLost() {
        guard displays == 0 else { return }
        close { _ in true }
        onChange()
    }

    /// Expires overdue requests. Call at least once a second.
    public func tick() {
        let time = now()
        if time - lastPrune > 60 { prune() }
        guard pending.contains(where: { $0.expires <= time }) else { return }
        close { $0.expires <= time }
        onChange()
    }

    private func closeAll(session: String) { close { $0.session == session } }

    private func close(where match: (Pending) -> Bool) {
        let closing = pending.filter(match)
        guard !closing.isEmpty else { return }
        let ids = Set(closing.map(\.id))
        pending.removeAll { ids.contains($0.id) }
        for p in closing {
            sessions[p.session]?.state = .awaitingMac
            sessions[p.session]?.activity = "Check the Mac"
            refreshWaitingState(p.session)
            p.reply(nil)
        }
    }

    private func refreshWaitingState(_ key: String) {
        guard let next = pending.first(where: { $0.session == key }) else { return }
        sessions[key]?.state = next.kind == .approval ? .awaitingDecision : .awaitingReply
        sessions[key]?.activity = next.kind == .approval ? "Needs approval" : "Has a question"
    }

    public func clearHistory() {
        activity = []
        let open = Set(pending.map(\.session))
        sessions = sessions.filter { open.contains($0.key) || ![.ended, .finished, .denied, .failed, .interrupted].contains($0.value.state) }
        onChange()
    }

    /// History lives in memory only, for as long as the user chose.
    private func prune() {
        lastPrune = now()
        let oldest = Date().addingTimeInterval(-Double(historyHours) * 3600)
        activity.removeAll { $0.wall < oldest || historyHours == 0 }
        trim()
    }

    private func log(_ session: String, _ text: String) {
        guard historyHours > 0 else { return }
        activity.insert((Date(), session, text), at: 0)
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }

    private func trim() {
        let time = now()
        for (key, s) in sessions {
            let limit = s.state == .ended ? 60.0 : Double(max(historyHours, 1)) * 3600
            if time - s.updated > limit { sessions[key] = nil }
        }
        while sessions.count > 40, let oldest = sessions.values
            .filter({ s in !pending.contains { $0.session == s.key } })
            .min(by: { $0.updated < $1.updated }) {
            sessions[oldest.key] = nil
        }
    }

    // MARK: Snapshot

    public var orderedSessions: [Session] {
        func rank(_ s: SessionState) -> Int {
            switch s {
            case .awaitingDecision: return 0
            case .awaitingReply: return 1
            case .awaitingMac: return 2
            case .failed: return 3
            case .working: return 4
            case .denied, .finished, .interrupted: return 5
            case .idle: return 6
            case .ended: return 7
            }
        }
        func oldest(_ key: String) -> Double { pending.first { $0.session == key }?.created ?? .infinity }
        return sessions.values.sorted {
            let a = (rank($0.state), oldest($0.key), -$0.updated), b = (rank($1.state), oldest($1.key), -$1.updated)
            return a == b ? $0.key < $1.key : a < b
        }
    }

    /// Current state for a display. Times are durations, so clocks need not agree.
    public func snapshot() -> JSON {
        if locked { return ["locked": true, "sessions": [JSON](), "total": 0, "activity": [JSON]()] }
        let time = now()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func short(_ path: String) -> String {
            (path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path).clipped(60)
        }
        let list: [JSON] = orderedSessions.prefix(10).map { s in
            var item: JSON = [
                "id": s.key, "provider": s.provider, "project": s.project.clipped(40), "folder": short(s.folder),
                "branch": s.branch.clipped(60), "state": s.state.rawValue, "activity": s.activity.clipped(40), "detail": s.detail.clipped(90),
                "tests": s.tests, "elapsed_ms": s.turnStarted.map { Int((time - $0) * 1000) } ?? -1,
            ]
            let queue = pending.filter { $0.session == s.key }
            if let p = queue.first {
                var request: JSON = [
                    "id": p.id, "kind": p.kind.rawValue, "title": p.title.clipped(140), "body": p.body.clipped(140),
                    "folder": short(p.folder), "options": p.options, "queued": queue.count - 1,
                    "expires_ms": max(0, Int((p.expires - time) * 1000)),
                ]
                if p.kind == .approval {
                    let reason = policy.blockReason(tool: p.tool, input: p.input, folder: p.folder)
                    request["can_allow"] = reason == nil
                    request["reason"] = reason ?? ""
                }
                item["request"] = request
            }
            return item
        }
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        let recent: [JSON] = activity.prefix(12).compactMap { entry in
            guard let s = sessions[entry.session] else { return nil }
            return ["time": format.string(from: entry.wall), "project": s.project.clipped(30),
                    "provider": s.provider, "text": entry.text]
        }
        return ["locked": false, "sessions": list, "total": sessions.count, "activity": recent]
    }

    // MARK: Wording

    static func describe(_ tool: String, _ command: String) -> String {
        switch tool {
        case "Bash": return Commands.isTest(command) ? "Running tests" : "Running a command"
        case "Edit", "Write", "NotebookEdit": return "Editing files"
        case "Read", "Grep", "Glob": return "Reading files"
        case "WebFetch", "WebSearch": return "Searching the web"
        case "Agent", "Task": return "Running an agent"
        default: return "Using a tool"
        }
    }

    static func approvalTitle(_ tool: String, _ command: String) -> String {
        switch tool {
        case "Bash": return Commands.isTest(command) ? "Run project tests?" : "Run this command?"
        case "Edit", "Write", "NotebookEdit": return "Edit this file?"
        default: return "Use \(tool.clipped(30))?"
        }
    }

    static func body(_ tool: String, _ input: JSON) -> String {
        if tool == "Bash" { return input["command"] as? String ?? "" }
        if let path = input["file_path"] as? String { return (path as NSString).lastPathComponent }
        return ""
    }

    /// Only one single-choice question with two or three short options fits the display.
    static func question(_ input: JSON) -> (text: String, options: [String])? {
        guard let all = input["questions"] as? [JSON], all.count == 1, let q = all.first,
              q["multiSelect"] as? Bool != true,
              let text = q["question"] as? String, !text.isEmpty, text.count <= 110,
              let raw = q["options"] as? [JSON] else { return nil }
        let labels = raw.compactMap { $0["label"] as? String }
        guard labels.count == raw.count, (2...3).contains(labels.count), Set(labels).count == labels.count,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 32 }) else { return nil }
        return (text, labels)
    }
}

private extension Pending {
    func matches(tool: String, input: JSON, useID: String?) -> Bool {
        if let mine = toolUseID, let theirs = useID { return mine == theirs }
        return self.tool == tool && NSDictionary(dictionary: self.input).isEqual(to: input)
    }
}
