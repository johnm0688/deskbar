# Write a widget provider

A provider runs in the Mac app and publishes widgets made of data. The display already knows how to
draw them, so a new provider needs no firmware update. It can never send code to the display.

```swift
public protocol Provider: AnyObject {
    var id: String { get }
    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void)
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void)
    func stop()
}
```

| Stage | Rule |
|---|---|
| Configuration | Add a `Codable` struct to `Config`. Keep secrets in `SecretStore`, never in `Config` |
| Start | Publish a first widget soon, using `.unavailable` with a reason if there is no data |
| Update | Publish the whole widget again. Equal ones are not resent. Do slow work off the server queue |
| Action | Only actions in the last published widget arrive. Call `done(nil)` once the source confirms, or `done("Short reason")` |
| Stop | Cancel timers and connections. Its widgets are then removed |

Kinds are `metric`, `list`, `event`, `media`, `toggle`, `stepper` and `text`. Each widget has one owner:
another provider cannot replace it. Long text is cut, and at most 20 items and 4 actions are sent.

## Example

```swift
final class QueueProvider: Provider {
    let id = "queue"
    private var waiting = 3, publish: (Widget) -> Void = { _ in }
    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void) {
        self.publish = publish
        show()
    }
    private func show() {
        var w = Widget("queue", .metric, icon: "tasks", title: "Queue", value: "\(waiting)", detail: "Waiting")
        w.actions = [.init("clear", "Clear", style: "danger", confirm: "Clear the queue?")]
        publish(w)
    }
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void) {
        waiting = 0; show(); done(nil)
    }
    func stop() {}
}
```

`BuildsProvider` in `Providers.swift` is a complete sample. It shows the latest GitHub Actions run for whichever
repositories agents are working in, and `testBuildsFollowTheAgentsRepositories` shows how to test one without a network.
