import DeskbarCore
import SwiftUI

struct Panel: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    @State private var task = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Deskbar").font(.headline)
                Spacer()
                Label(model.online.isEmpty ? "No display" : "Display connected",
                      systemImage: model.online.isEmpty ? "circle.dashed" : "checkmark.circle.fill").font(.caption)
            }
            Divider()
            if model.sessions.isEmpty { Text("No active sessions.").foregroundStyle(.secondary) }
            ForEach(model.sessions.prefix(6), id: \.key) { s in
                Button { Model.open(s) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(s.project).bold()
                            Text(s.provider == "codex" ? "Codex" : "Claude Code").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(s.activity).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(model.requests.filter { $0.kind == .approval && $0.tool == "Bash" }, id: \.id) { request in
                let command = request.input["command"] as? String ?? ""
                if Policy.unsafeReason(command) == nil, model.policy[request.folder]?.contains(command) != true {
                    VStack(alignment: .leading) {
                        Text(command).font(.system(.caption, design: .monospaced))
                        Button("Let Deskbar allow this exact command") { model.changePolicy { $0.add(command, folder: request.folder) } }
                    }
                }
            }
            Divider()
            HStack {
                TextField("Add a task", text: $task).textFieldStyle(.roundedBorder).onSubmit(add)
                Button("Add", action: add).disabled(task.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Button("Settings…") { openWindow(id: "settings"); NSApp.activate(ignoringOtherApps: true) }
                Button("Open simulator") { Model.openSimulator() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
    private func add() { model.taskList.add(task); task = "" }
}
