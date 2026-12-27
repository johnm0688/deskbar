import AppKit
import DeskbarCore
import SwiftUI

struct DeskbarApp: App {
    static var model: Model!
    @StateObject private var model = DeskbarApp.model
    init() { NSApplication.shared.setActivationPolicy(.accessory) }
    var body: some Scene {
        MenuBarExtra {
            Panel(model: model)
        } label: {
            Image(systemName: model.requests.isEmpty ? "rectangle" : "rectangle.badge.checkmark")
        }
        .menuBarExtraStyle(.window)
        Window("Deskbar Settings", id: "settings") { SettingsView(model: model) }
            .windowResizability(.contentMinSize)
    }
}

// Automated tests use their own folder, never the Keychain, and only this machine's loopback.
let testing = ProcessInfo.processInfo.environment["DESKBAR_DIR"]?.isEmpty == false
let server = Server(engine: Engine(policy: Policy(url: Paths.policy)), config: Paths.config,
                    secrets: testing ? FileSecretStore(Paths.directory) : KeychainStore(), loopbackOnly: testing)
do {
    try server.start()
} catch SocketError.alreadyRunning {
    print("Deskbar is already running."); exit(0)
} catch {
    print("Deskbar could not start: \(error)"); exit(1)
}
if CommandLine.arguments.contains("--headless") {
    let tasks = TasksProvider(url: Paths.tasks)
    server.queue.async { server.add(tasks) }
    signal(SIGUSR1, SIG_IGN)  // Tests use this to stand in for locking the Mac.
    let lock = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: server.queue)
    lock.setEventHandler { server.setLocked(!server.engine.locked) }
    if testing { lock.resume() }
    dispatchMain()
} else if testing, let at = CommandLine.arguments.firstIndex(of: "--pictures"), CommandLine.arguments.count > at + 1 {
    // Draws the app's own views to files, without showing them.
    let folder = URL(fileURLWithPath: CommandLine.arguments[at + 1]), model = Model(server: server)
    NSApplication.shared.setActivationPolicy(.prohibited)
    var views: [(String, AnyView, NSSize)] = [("menu", AnyView(Panel(model: model)), NSSize(width: 380, height: 420))]
    for tab in SettingsView.tabs { views.append((tab, AnyView(SettingsView(model: model, tab: tab)), NSSize(width: 720, height: 780))) }
    let windows = views.map { name, view, size in
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top).background(Color(nsColor: .windowBackgroundColor)))
        return (name, window)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        for (name, window) in windows {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
        }
        exit(0)
    }
    NSApplication.shared.run()
} else {
    DeskbarApp.model = Model(server: server)
    DeskbarApp.main()
}
