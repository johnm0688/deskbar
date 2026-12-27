import Foundation

/// Names the project an agent is working in, from its folder alone.
public struct Repo: Equatable {
    public var project: String, branch: String, root: String

    public static func inspect(_ folder: String) -> Repo {
        let files = FileManager.default
        var dir = URL(fileURLWithPath: folder).standardizedFileURL
        let fallback = Repo(project: dir.lastPathComponent, branch: "", root: folder)
        for _ in 0..<40 where dir.path != "/" {
            let git = dir.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if files.fileExists(atPath: git.path, isDirectory: &isFolder) {
                var name = dir.lastPathComponent, data = git
                if !isFolder.boolValue {
                    // A worktree: its .git file points into the main repository.
                    guard let text = small(git), text.hasPrefix("gitdir: ") else { return fallback }
                    let target = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                    data = URL(fileURLWithPath: target, relativeTo: dir).standardizedFileURL
                    if data.deletingLastPathComponent().lastPathComponent == "worktrees" {
                        let main = data.deletingLastPathComponent().deletingLastPathComponent()
                        if main.lastPathComponent == ".git" { name = main.deletingLastPathComponent().lastPathComponent }
                    }
                }
                let head = small(data.appendingPathComponent("HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return Repo(project: name, branch: head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst(16)) : "", root: dir.path)
            }
            dir.deleteLastPathComponent()
        }
        return fallback
    }

    private static func small(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4096)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
