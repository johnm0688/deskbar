import DeskbarCore
import EventKit

/// Keeps tasks the same as a Reminders list called Deskbar. Other lists are never read or changed.
final class RemindersLink {
    private let store = EKEventStore(), tasks: TasksProvider, queue = DispatchQueue(label: "deskbar.reminders")
    private var observer: NSObjectProtocol?, stopped = false, planned = false
    var onProblem: (String) -> Void = { _ in }
    init(_ tasks: TasksProvider) { self.tasks = tasks }

    func start() {
        store.requestFullAccessToReminders { [weak self] granted, _ in
            guard let self else { return }
            guard granted else { return self.onProblem("Allow Reminders in System Settings › Privacy & Security.") }
            self.observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: self.store, queue: nil) { [weak self] _ in self?.sync() }
            self.sync()
        }
    }
    func stop() { queue.async { self.stopped = true }; observer.map(NotificationCenter.default.removeObserver) }

    func sync() {
        queue.async { [self] in
            guard !planned, !stopped else { return }
            planned = true
            queue.asyncAfter(deadline: .now() + 0.5) { [self] in planned = false; if !stopped { run() } }
        }
    }
    private func list() -> EKCalendar? {
        if let found = store.calendars(for: .reminder).first(where: { $0.title == "Deskbar" && $0.allowsContentModifications }) { return found }
        let new = EKCalendar(for: .reminder, eventStore: store)
        new.title = "Deskbar"
        new.source = store.defaultCalendarForNewReminders()?.source
        guard new.source != nil, (try? store.saveCalendar(new, commit: true)) != nil else { return nil }
        tasks.edit(quietly: true) { ReminderSync.forget(&$0) }
        return new
    }
    private func run() {
        guard let list = list() else { return onProblem("The Deskbar list could not be created in Reminders.") }
        let wait = DispatchSemaphore(value: 0)
        var found: [EKReminder]?
        store.fetchReminders(matching: store.predicateForReminders(in: [list])) { found = $0; wait.signal() }
        // Without a full answer, a missing reminder would look like a deleted one.
        guard wait.wait(timeout: .now() + 10) == .success, let reminders = found else { return }
        let byID = Dictionary(reminders.map { ($0.calendarItemIdentifier, $0) }) { a, _ in a }
        let remote = reminders.map { ReminderSync.Remote(id: $0.calendarItemIdentifier, text: $0.title ?? "", done: $0.isCompleted) }
        var changes: [ReminderSync.Change] = []
        let before = tasks.tasks
        tasks.edit(quietly: true) { changes = ReminderSync.merge(&$0, remote) }
        for change in changes {
            switch change {
            case .create(let task, let text, let done):
                let r = EKReminder(eventStore: store)
                (r.title, r.isCompleted, r.calendar) = (text, done, list)
                guard (try? store.save(r, commit: true)) != nil else { continue }
                tasks.edit(quietly: true) { all in if let i = all.firstIndex(where: { $0.id == task }) { all[i].remote = r.calendarItemIdentifier } }
            case .update(let new):
                guard let r = byID[new.id] else { continue }
                (r.title, r.isCompleted) = (ReminderSync.title(r.title ?? "", new.text), new.done)
                try? store.save(r, commit: true)
            case .delete(let id): if let r = byID[id] { try? store.remove(r, commit: true) }
            }
        }
        if tasks.tasks != before { tasks.announce() }
    }
}
