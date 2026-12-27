import Foundation

/// Undoes what Deskbar set up on this Mac, and nothing else.
public enum Uninstaller {
    static let files = ["config.json", "policy.json", "tasks.json", "hook.sock", "display.sock"]

    /// Returns a sentence for anything that could not be removed. Keys and data stay if an agent
    /// file cannot be cleaned, so it can be tried again.
    public static func run(installers: [HookInstaller], devices: [String], secrets: SecretStore, directory: URL) -> [String] {
        var problems: [String] = []
        for installer in installers where installer.state() != .missing {
            do { _ = try installer.apply(installer.plan(install: false)) } catch {
                problems.append("\(installer.agent.name) hooks could not be removed from \(installer.file.path).")
            }
        }
        guard problems.isEmpty else { return problems }
        for id in devices { secrets.set("device-" + id, nil) }
        secrets.set("home", nil)
        for name in files {
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do { try FileManager.default.removeItem(at: url) } catch { problems.append("\(url.path) could not be removed.") }
        }
        // Succeeds only when nothing else is in the folder.
        rmdir(directory.path)
        return problems
    }
}
