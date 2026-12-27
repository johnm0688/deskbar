import Foundation

public typealias JSON = [String: Any]

public enum Paths {
    /// Tests set DESKBAR_DIR. Unix socket paths must stay under 104 bytes.
    public static var directory: URL {
        if let custom = ProcessInfo.processInfo.environment["DESKBAR_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Deskbar", isDirectory: true)
    }
    public static var hookSocket: String { directory.appendingPathComponent("hook.sock").path }
    public static var displaySocket: String { directory.appendingPathComponent("display.sock").path }
    public static var policy: URL { directory.appendingPathComponent("policy.json") }
    public static var config: URL { directory.appendingPathComponent("config.json") }
    public static var tasks: URL { directory.appendingPathComponent("tasks.json") }
}

/// Seconds that keep counting while the Mac sleeps, so requests expire across sleep.
public func monotonicNow() -> Double {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
}

/// Replaces a file in one step, readable only by this user.
public func writePrivate(_ data: Data, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temporary = url.appendingPathExtension("new")
    try? FileManager.default.removeItem(at: temporary)
    guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
    if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
}

public func encodeLine(_ object: JSON) -> Data {
    var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    data.append(0x0A)
    return data
}

public func decodeObject(_ data: Data) -> JSON? {
    (try? JSONSerialization.jsonObject(with: data)) as? JSON
}

extension String {
    /// Limits characters and bytes, since the display's limits are in bytes.
    func clipped(_ limit: Int) -> String {
        if count <= limit && utf8.count <= limit * 3 { return self }
        var out = String(prefix(limit - 1))
        while out.utf8.count > limit * 3 { out.removeLast() }
        return out + "…"
    }
}
