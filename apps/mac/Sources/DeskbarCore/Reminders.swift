import Foundation

/// Keeps tasks and one Apple Reminders list the same. Only decides; the app reads and writes Reminders.
public enum ReminderSync {
    public struct Remote: Equatable {
        public var id: String, text: String, done: Bool
        public init(id: String, text: String, done: Bool) { self.id = id; self.text = text; self.done = done }
    }
    public enum Change: Equatable { case create(task: String, text: String, done: Bool), update(Remote), delete(String) }

    /// The list is new, perhaps because it was deleted or the account changed. Keep every task and start again.
    public static func forget(_ tasks: inout [TasksProvider.Task]) {
        tasks.removeAll { $0.deleted == true }
        for i in tasks.indices { (tasks[i].remote, tasks[i].edited) = (nil, nil) }
    }
    /// Titles here are cut short, so a longer one in Reminders is kept unless it really differs.
    public static func title(_ old: String, _ new: String) -> String { old.clipped(70) == new ? old : new }

    /// What to change in Reminders. `tasks` is edited in place. When both sides changed, the Mac's edit wins.
    public static func merge(_ tasks: inout [TasksProvider.Task], _ remote: [Remote]) -> [Change] {
        var changes: [Change] = [], left = Dictionary(remote.map { ($0.id, $0) }) { a, _ in a }
        tasks = tasks.compactMap { task in
            var t = task
            guard let id = t.remote else {
                if t.deleted != true { changes.append(.create(task: t.id, text: t.text, done: t.done != nil)) }
                return t.deleted == true ? nil : t
            }
            guard let r = left.removeValue(forKey: id) else { return nil }  // Deleted in Reminders.
            if t.deleted == true { changes.append(.delete(id)); return nil }
            if t.edited == true { t.edited = nil; changes.append(.update(.init(id: id, text: t.text, done: t.done != nil))); return t }
            t.text = r.text.clipped(70)
            if r.done != (t.done != nil) { t.done = r.done ? Date() : nil }
            return t
        }
        for r in remote where left[r.id] != nil && !r.done && !r.text.isEmpty {
            var t = TasksProvider.Task(r.text.clipped(70))
            t.remote = r.id
            tasks.append(t)
        }
        return changes
    }
}
