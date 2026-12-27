import Foundation

/// Exact commands the user has agreed may be allowed from the display, per folder.
/// Being listed never approves anything by itself: it only enables the Allow button.
public final class Policy {
    private let url: URL?
    public private(set) var commands: [String: [String]] = [:]

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode([String: [String]].self, from: data) {
            commands = stored
        }
    }

    public func add(_ command: String, folder: String) {
        guard Policy.unsafeReason(command) == nil else { return }
        var list = commands[folder] ?? []
        if !list.contains(command) { list.append(command) }
        commands[folder] = list
        save()
    }

    public func remove(_ command: String, folder: String) {
        commands[folder]?.removeAll { $0 == command }
        if commands[folder]?.isEmpty == true { commands[folder] = nil }
        save()
    }

    private func save() {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(commands) { writePrivate(data, to: url) }
    }

    /// Why a command can never be allowed from the display, even if listed.
    public static func unsafeReason(_ command: String) -> String? {
        if command.isEmpty || command.count > 90 { return "Too long to show in full" }
        if command.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value > 0x7E }) {
            return "Contains hidden or special characters"
        }
        if command.contains(where: { ";|&<>$`\\(){}".contains($0) }) { return "Combines several commands" }
        let words = command.split(separator: " ")
        let first = words.first.map { String($0.split(separator: "/").last ?? "") } ?? ""
        if ["sudo", "su", "doas"].contains(first) { return "Needs administrator rights" }
        return nil
    }

    /// nil means the display may offer Allow once.
    public func blockReason(tool: String, input: JSON, folder: String) -> String? {
        guard tool == "Bash", let command = input["command"] as? String else {
            return "Only shell commands can be allowed here"
        }
        if let reason = Policy.unsafeReason(command) { return reason }
        // Unknown options could change what runs, so they go to the Mac.
        if !Set(input.keys).isSubset(of: ["command", "description", "timeout"]) {
            return "Has options to check on the Mac"
        }
        if commands[folder]?.contains(command) != true { return "Not on your approved list" }
        return nil
    }
}

public enum Commands {
    public static func isTest(_ command: String) -> Bool {
        let pattern = #"^(\S*/)?((npm|yarn|pnpm)( run)? test|pytest|python3? -m (unittest|pytest)|swift test|cargo test|go test|make test|ctest|xcodebuild\b.*\btest)(\s|$)"#
        return Policy.unsafeReason(command) == nil
            && command.range(of: pattern, options: .regularExpression) != nil
    }
}
