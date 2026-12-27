import DeskbarCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    static let tabs = ["agents", "displays", "dashboard", "widgets", "general"]
    @ObservedObject var model: Model
    @State var tab = tabs[0]
    var body: some View {
        TabView(selection: $tab) {
            AgentsTab(model: model).tabItem { Label("Agents", systemImage: "terminal") }.tag("agents")
            DevicesTab(model: model).tabItem { Label("Displays", systemImage: "display") }.tag("displays")
            DashboardTab(model: model).tabItem { Label("Dashboard", systemImage: "square.grid.2x2") }.tag("dashboard")
            WidgetsTab(model: model).tabItem { Label("Widgets", systemImage: "puzzlepiece") }.tag("widgets")
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }.tag("general")
        }
        .padding()
        .frame(minWidth: 680, minHeight: 520)
    }
}

private struct AgentsTab: View {
    @ObservedObject var model: Model
    @State private var states: [String: HookInstaller.State] = [:]
    @State private var review: (installer: HookInstaller, change: HookInstaller.Change)?
    @State private var message = ""

    var body: some View {
        Form {
            Section("Connections") {
                ForEach(HookInstaller.Agent.allCases) { agent in
                    let state = states[agent.id] ?? .missing
                    HStack {
                        VStack(alignment: .leading) {
                            Text(agent.name)
                            Text(caption(state)).font(.caption).foregroundStyle(state == .needsRepair || state == .unreadable ? .orange : .secondary)
                        }
                        Spacer()
                        if state != .unreadable {
                            if state != .installed { Button(state == .missing ? "Connect…" : "Repair…") { plan(agent, true) } }
                            if state != .missing { Button("Disconnect…") { plan(agent, false) } }
                        }
                    }
                }
                Text("You see the exact change before anything is written, and your current file is backed up. Codex also asks you to trust new hooks.")
                    .font(.caption).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).font(.caption) }
            }
            Section("Commands Deskbar can allow") {
                if model.policy.isEmpty { Text("None. When an agent asks to run a safe command, you can add it from the menu bar.").foregroundStyle(.secondary) }
                ForEach(model.policy.keys.sorted(), id: \.self) { folder in
                    ForEach(model.policy[folder] ?? [], id: \.self) { command in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(command).font(.system(.body, design: .monospaced))
                                Text(folder).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") { model.changePolicy { $0.remove(command, folder: folder) } }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .sheet(isPresented: Binding { review != nil } set: { if !$0 { review = nil } }) {
            if let review {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Change to \(review.change.file.path)").font(.headline)
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(review.change.diff.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                Text(line).foregroundStyle(line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .secondary)
                            }
                        }.font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding(8)
                    }.frame(width: 620, height: 340).background(.quaternary)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { self.review = nil }
                        Button("Back up and apply") { apply(review.installer, review.change) }.keyboardShortcut(.defaultAction)
                    }
                }.padding()
            }
        }
    }
    private func caption(_ s: HookInstaller.State) -> String {
        switch s {
        case .installed: return "Connected. Restart open sessions to include them."
        case .needsRepair: return "Set up by another copy or version of Deskbar"
        case .missing: return "Not connected"
        case .unreadable: return "Its settings file is not valid JSON. Fix that first."
        }
    }
    private func refresh() { for a in HookInstaller.Agent.allCases { states[a.id] = HookInstaller(a, helper: Model.helper).state() } }
    private func plan(_ agent: HookInstaller.Agent, _ install: Bool) {
        let installer = HookInstaller(agent, helper: Model.helper)
        do { review = (installer, try installer.plan(install: install)) } catch { message = "Could not read \(installer.file.path)." }
    }
    private func apply(_ installer: HookInstaller, _ change: HookInstaller.Change) {
        do {
            let backup = try installer.apply(change)
            message = backup.map { "Done. Backup: \($0.path)" } ?? "Done."
        } catch HookInstaller.Problem.changedMeanwhile { message = "The file changed while you were reviewing it. Nothing was written. Try again."
        } catch { message = "Could not write the file: \(error.localizedDescription)" }
        review = nil
        refresh()
    }
}

private struct DevicesTab: View {
    @ObservedObject var model: Model
    @State private var adding = false
    @State private var profile = "bar-8.8"
    @State private var removing: PairedDevice?

    var body: some View {
        Form {
            Section("Displays") {
                if model.config.devices.isEmpty { Text("No displays paired.").foregroundStyle(.secondary) }
                ForEach(model.config.devices) { device in
                    let info = model.online[device.id]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(device.name)
                                Text("\(device.board), \(device.width) × \(device.height)" + (info.map { ", firmware \($0["firmware"] as? String ?? "?")" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(info == nil ? "Offline" : "Connected").foregroundStyle(info == nil ? Color.secondary : .green)
                            Button("Update…") { pick(device.id) }.disabled(info == nil || (model.update != nil && model.update?.outcome == nil))
                            Button("Remove…") { removing = device }
                        }
                        if let u = model.update, u.device == device.id {
                            if let outcome = u.outcome { Text(outcome.isEmpty ? "Sent. The display restarts and checks itself." : outcome).font(.caption) } else { ProgressView(value: u.progress) }
                        }
                        if let problem = model.layoutProblems[device.id], !problem.isEmpty { Text("Kept its previous dashboard: \(problem)").font(.caption).foregroundStyle(.orange) }
                    }
                }
                Button("Add display…") { adding = true }
            }
            Section("Simulator") {
                Picker("Panel", selection: $profile) { ForEach(Model.profiles, id: \.id) { Text($0.name).tag($0.id) } }
                HStack {
                    Button("Open") { Model.openSimulator(["--profile", profile]) }
                    Button("Open demo") { Model.openSimulator(["--profile", profile, "--demo"]) }
                    if model.online["simulator"] != nil { Text("Connected").foregroundStyle(.green) }
                }
                Text("Shows your dashboard at that size. It works like a real display, on this Mac only.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding, onDismiss: model.endPairing) { PairingView(model: model) }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }) {
            Button("Remove", role: .destructive) { if let id = removing?.id { model.server.queue.async { model.server.revoke(id) } } }
        } message: { Text("Its key is deleted. To use it again, pair it over USB.") }
    }
    private func pick(_ device: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { model.install(url, on: device) }
    }
}

private struct PairingView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var ports = SerialPort.list()
    @State private var port = ""
    @State private var ssid = ""
    @State private var password = ""
    @State private var host = ProcessInfo.processInfo.hostName

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a display").font(.title2)
            switch model.pairing {
            case nil:
                Text("Connect the display to this Mac with a USB data cable.")
                Form {
                    HStack {
                        Picker("USB port", selection: $port) {
                            Text("Choose").tag("")
                            ForEach(ports, id: \.self) { Text($0.replacingOccurrences(of: "/dev/cu.", with: "")).tag($0) }
                        }
                        Button("Refresh") { ports = SerialPort.list() }
                    }
                    TextField("Wi-Fi name", text: $ssid)
                    SecureField("Wi-Fi password", text: $password)
                    TextField("This Mac’s address", text: $host)
                }
                Text("The password goes to the display over USB after you both confirm a code. Deskbar does not keep it.").font(.caption).foregroundStyle(.secondary)
            case .looking: ProgressView("Looking for the display…")
            case .confirm(let code):
                Text(code).font(.system(size: 44, weight: .bold, design: .rounded))
                Text("Is the same code on the display? Confirm it there too.")
            case .waitingForDisplay: ProgressView("Now confirm on the display…")
            case .sending: ProgressView("Saving…")
            case .done: Label("Paired. You can unplug it from this Mac.", systemImage: "checkmark.circle.fill")
            case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(model.pairing == .done ? "Done" : "Cancel") { model.endPairing(); dismiss() }
                switch model.pairing {
                case nil:
                    Button("Continue") { model.pair(port: port, ssid: ssid, password: password, host: host); password = "" }
                        .disabled(port.isEmpty || ssid.isEmpty || host.isEmpty).keyboardShortcut(.defaultAction)
                case .confirm: Button("Codes match") { model.confirmPairing() }.keyboardShortcut(.defaultAction)
                case .failed: Button("Try again") { model.endPairing() }
                default: EmptyView()
                }
            }
        }.padding(20).frame(width: 460)
    }
}

private struct DashboardTab: View {
    @ObservedObject var model: Model
    @State private var target = ""      // a device, or empty for every display
    @State private var draft = Layout.standard
    @State private var undo: [Layout] = []
    @State private var message = ""

    private var saved: Layout { target.isEmpty ? model.config.layout : model.config.layout(for: target) }
    private var sources: [(id: String, name: String)] {
        let builtIn = WidgetNames.builtIn
        return builtIn + model.widgets.filter { w in !builtIn.contains { $0.0 == w.id } }.map { ($0.id, $0.title) }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Dashboard for", selection: $target) {
                    Text("Every display").tag("")
                    ForEach(model.config.devices) { Text($0.name).tag($0.id) }
                }.frame(maxWidth: 300)
                Menu("Template") { ForEach(Layout.templates, id: \.name) { t in Button(t.name) { edit { $0.pages = t.layout.pages } } } }.frame(width: 110)
                Spacer()
                Button("Undo") { if let last = undo.popLast() { draft = last } }.disabled(undo.isEmpty)
                Button("Import…", action: importFile)
                Button("Export…", action: export)
            }
            List {
                ForEach($draft.pages) { $page in
                    Section {
                        TextField("Page name", text: $page.name)
                        GeometryReader { g in  // Proportions as on a wide display. Smaller panels move tiles to extra pages.
                            HStack(spacing: 4) {
                                let total = max(1, page.tiles.map(\.span).reduce(0, +))
                                ForEach(page.tiles) { t in
                                    Text(name(t.widget)).font(.caption).lineLimit(1)
                                        .frame(width: max(0, (g.size.width - CGFloat(page.tiles.count - 1) * 4) * CGFloat(t.span) / CGFloat(total)), height: 46)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }.frame(height: 46)
                        ForEach($page.tiles) { $tile in
                            HStack {
                                Picker("Source", selection: $tile.widget) {
                                    ForEach(sources, id: \.id) { Text($0.name).tag($0.id) }
                                    if !sources.contains(where: { $0.id == tile.widget }) { Text(tile.widget).tag(tile.widget) }
                                }.labelsHidden()
                                Stepper("Width \(tile.span)", value: $tile.span, in: 1...3).fixedSize()
                                Button { edit { l in change(&l, page.id) { p in p.tiles.removeAll { $0.id == tile.id } } } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.plain).disabled(page.tiles.count == 1).help("Remove tile")
                            }
                        }.onMove { from, to in edit { l in change(&l, page.id) { $0.tiles.move(fromOffsets: from, toOffset: to) } } }
                        HStack {
                            Button("Add tile") { edit { l in change(&l, page.id) { $0.tiles.append(Tile("clock")) } } }.disabled(page.tiles.count >= 12)
                            Spacer()
                            Button("Duplicate page") { edit { l in if let i = l.pages.firstIndex(where: { $0.id == page.id }) { l.pages.insert(Page(page.name, page.tiles.map { Tile($0.widget, span: $0.span) }), at: i + 1) } } }.disabled(draft.pages.count >= 8)
                            Button("Remove page") { edit { l in l.pages.removeAll { $0.id == page.id } } }.disabled(draft.pages.count == 1)
                        }
                    }
                }
            }
            HStack {
                Button("Add page") { edit { $0.pages.append(Page("New page", [Tile("clock")])) } }.disabled(draft.pages.count >= 8)
                Text(draft.problem() ?? message).font(.caption).foregroundStyle(draft.problem() == nil ? Color.secondary : .orange)
                Spacer()
                Button("Discard changes") { load() }.disabled(draft == saved)
                Button("Send to display", action: send).disabled(draft.problem() != nil || draft == saved).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear(perform: load)
        .onChange(of: target) { _, _ in load() }
    }
    private func name(_ id: String) -> String { sources.first { $0.id == id }?.name ?? id }
    private func load() { draft = saved; undo = []; message = "" }
    private func edit(_ body: (inout Layout) -> Void) { undo.append(draft); body(&draft); if undo.count > 50 { undo.removeFirst() } }
    private func change(_ layout: inout Layout, _ page: UUID, _ body: (inout Page) -> Void) {
        if let i = layout.pages.firstIndex(where: { $0.id == page }) { body(&layout.pages[i]) }
    }
    private func send() {
        let layout = draft, id = target
        model.change { if id.isEmpty { $0.layout.pages = layout.pages } else { var next = $0.layout(for: id); next.pages = layout.pages; $0.deviceLayouts[id] = next } }
        message = model.online.isEmpty ? "Saved. Displays get it when they connect." : "Sent."
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Deskbar dashboard.json"
        if panel.runModal() == .OK, let url = panel.url, let data = try? JSONEncoder().encode(draft) { try? data.write(to: url) }
    }
    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), data.count < 100_000, let layout = try? JSONDecoder().decode(Layout.self, from: data) else { message = "That file is not a Deskbar dashboard."; return }
        if let problem = layout.problem() { message = problem } else { edit { $0.pages = layout.pages } }
    }
}

private struct WidgetsTab: View {
    @ObservedObject var model: Model
    @State private var token = ""
    @State private var entities = ""
    @State private var latitude = ""
    @State private var longitude = ""

    var body: some View {
        Form {
            Section("Calendar") {
                Toggle("Show Apple Calendar", isOn: model.bind(\.calendar.enabled))
                if model.config.calendar.enabled {
                    Toggle("Show only “Busy”", isOn: model.bind(\.calendar.busyOnly))
                    Picker("Highlight", selection: model.bind(\.calendar.remindMinutes)) { Text("5 minutes before").tag(5); Text("15 minutes before").tag(15) }
                    ForEach(CalendarProvider.calendars(), id: \.id) { c in
                        Toggle(c.name, isOn: Binding { !model.config.calendar.hidden.contains(c.id) } set: { on in
                            model.change { $0.calendar.hidden.removeAll { $0 == c.id }; if !on { $0.calendar.hidden.append(c.id) } }
                        })
                    }
                }
            }
            Section("Tasks") {
                ForEach(model.tasks) { task in
                    HStack {
                        Text(task.text).strikethrough(task.done != nil)
                        Spacer()
                        Button("Delete") { model.taskList.delete(task.id) }
                    }
                }
                Text("Add tasks from the menu bar. Completed ones clear the next day.").font(.caption).foregroundStyle(.secondary)
                Toggle("Keep in step with a Reminders list called Deskbar", isOn: model.bind(\.reminders))
                if model.config.reminders, !model.remindersProblem.isEmpty { Text(model.remindersProblem).font(.caption).foregroundStyle(.orange) }
            }
            Section("Calls") {
                Toggle("Show and control Zoom calls", isOn: Binding { model.config.calls } set: { on in
                    if on { Model.askForAccessibility() }
                    model.change { $0.calls = on }
                })
                Text("Needs Accessibility access to read Zoom’s menus, in English. Other calling apps cannot be controlled. Add task listens through this Mac’s microphone, only after you tap it. Speech is recognised on this Mac and nothing is kept unless you add it. Tell others on the call first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Turn the page by itself") {
                Toggle("During a call", isOn: model.bind(\.follow.calls)).disabled(!model.config.calls)
                Toggle("Before a meeting", isOn: model.bind(\.follow.meetings)).disabled(!model.config.calendar.enabled)
                ForEach(model.config.follow.apps, id: \.app) { rule in
                    HStack {
                        Text(rule.name)
                        Spacer()
                        Picker("", selection: Binding { rule.widget } set: { widget in
                            model.change { c in if let i = c.follow.apps.firstIndex(where: { $0.app == rule.app }) { c.follow.apps[i].widget = widget } }
                        }) { ForEach(WidgetNames.builtIn, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().frame(width: 180)
                        Button("Remove") { model.change { $0.follow.apps.removeAll { $0.app == rule.app } } }
                    }
                }
                Menu("Add an app…") {
                    ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }, id: \.processIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier!) {
                            model.change { c in
                                guard !c.follow.apps.contains(where: { $0.app == app.bundleIdentifier! }), c.follow.apps.count < 20 else { return }
                                c.follow.apps.append(.init(app: app.bundleIdentifier!, name: app.localizedName ?? app.bundleIdentifier!, widget: "sessions"))
                            }
                        }
                    }
                }
                Text("Requests always come first. If you used the display in the last 30 seconds, it stays where it is.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Music") {
                Toggle("Show Apple Music or Spotify", isOn: model.bind(\.music))
            }
            Section("Builds") {
                Toggle("Show GitHub Actions for projects agents are working in", isOn: model.bind(\.builds))
                Text("Uses the gh command and the account it is signed in to. Read only.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Weather") {
                Toggle("Show weather", isOn: model.bind(\.weather.enabled)).disabled(Double(latitude) == nil || Double(longitude) == nil)
                TextField("Place name", text: model.bind(\.weather.place))
                HStack {
                    TextField("Latitude", text: $latitude).onSubmit(saveWeather)
                    TextField("Longitude", text: $longitude).onSubmit(saveWeather)
                    Button("Save", action: saveWeather)
                }
                Text("The coordinates, to about 1 km, are sent to open-meteo.com.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Home Assistant") {
                Toggle("Connect to Home Assistant", isOn: model.bind(\.home.enabled))
                TextField(text: model.bind(\.home.url)) { Text(verbatim: "Address, such as http://homeassistant.local:8123") }
                SecureField("Long-lived access token", text: $token)
                TextField("Entities, separated by commas", text: $entities)
                Button("Save") {
                    let list = entities.split(whereSeparator: { ",\n ".contains($0) }).map(String.init)
                    model.change { $0.home.entities = Array(list.prefix(12)) }
                    if !token.isEmpty { model.setHomeToken(token); token = "" }
                }
                Text("Only these entities are shown or controlled. Locks, covers and alarms are display only. The token stays in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            entities = model.config.home.entities.joined(separator: ", ")
            if model.config.weather.latitude != 0 || model.config.weather.longitude != 0 { latitude = "\(model.config.weather.latitude)"; longitude = "\(model.config.weather.longitude)" }
        }
    }
    private func saveWeather() {
        guard let a = Double(latitude), let b = Double(longitude), abs(a) <= 90, abs(b) <= 180 else { return }
        model.change { $0.weather.latitude = a; $0.weather.longitude = b }
    }
}

private struct GeneralTab: View {
    @ObservedObject var model: Model
    @State private var login = Model.opensAtLogin
    @State private var removing = false
    @State private var left: [String] = []

    private func time(_ path: WritableKeyPath<Config, Int>) -> Binding<Date> {
        let day = Calendar.current.startOfDay(for: Date()), b = model.bind(path)
        return Binding { day.addingTimeInterval(Double(b.wrappedValue) * 60) } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            b.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }
    private func percent(_ path: WritableKeyPath<Config, Int>) -> Binding<Double> {
        let b = model.bind(path)
        return Binding { Double(b.wrappedValue) } set: { b.wrappedValue = Int($0) }
    }

    var body: some View {
        Form {
            Section("Display") {
                Slider(value: percent(\.display.brightness), in: 10...100, step: 5) { Text("Brightness") }
                Slider(value: percent(\.display.night_brightness), in: 5...100, step: 5) { Text("Night brightness") }
                DatePicker("Night starts", selection: time(\.display.night_from), displayedComponents: .hourAndMinute)
                DatePicker("Night ends", selection: time(\.display.night_to), displayedComponents: .hourAndMinute)
                Picker("Dim when idle", selection: model.bind(\.display.idle_minutes)) {
                    Text("Never").tag(0); ForEach([2, 5, 10, 30, 60], id: \.self) { Text("After \($0) minutes").tag($0) }
                }
                Toggle("Light theme", isOn: model.bind(\.display.light))
                Toggle("24-hour clock", isOn: model.bind(\.display.clock24))
            }
            Section("Alerts") {
                Toggle("Wake the display for new requests", isOn: model.bind(\.display.alerts))
                DatePicker("Quiet from", selection: time(\.display.quiet_from), displayedComponents: .hourAndMinute)
                DatePicker("Quiet until", selection: time(\.display.quiet_to), displayedComponents: .hourAndMinute)
                Text("Set both to the same time for no quiet hours.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Toggle("Hide everything while this Mac is locked", isOn: model.bind(\.hideWhenLocked))
                Picker("Keep activity for", selection: model.bind(\.historyHours)) {
                    Text("Off").tag(0); Text("1 hour").tag(1); Text("24 hours").tag(24); Text("7 days").tag(168)
                }
                Text("Activity stays in memory and is never saved to disk.").font(.caption).foregroundStyle(.secondary)
                Button("Clear activity now") { model.server.queue.async { model.server.engine.clearHistory() } }
            }
            Section("App") {
                Toggle("Open at login", isOn: $login).onChange(of: login) { _, on in Model.opensAtLogin = on; login = Model.opensAtLogin }
                Button("Copy diagnostics") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.diagnostics(), forType: .string)
                }
                Text("Versions and connection events only. No commands, project names, folders or keys.").font(.caption).foregroundStyle(.secondary)
                Button("Uninstall Deskbar…", role: .destructive) { removing = true }
                ForEach(left, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            }
            .confirmationDialog("Uninstall Deskbar?", isPresented: $removing) {
                Button("Uninstall and quit", role: .destructive) { left = model.uninstall() }
            } message: {
                Text("This removes Deskbar’s hooks from your agent settings, after backing them up, and deletes its settings, tasks and display keys. Other hooks stay. Then drag Deskbar to the Trash.")
            }
        }.formStyle(.grouped)
    }
}

enum WidgetNames {
    static let builtIn = [("sessions", "Agent sessions"), ("clock", "Clock"), ("focus", "Focus timer"), ("tasks", "Tasks"), ("calendar", "Calendar"),
                       ("music", "Music"), ("call", "Call"), ("weather", "Weather"), ("home", "Home Assistant"), ("builds", "Builds"), ("controls", "Display controls")]
}
