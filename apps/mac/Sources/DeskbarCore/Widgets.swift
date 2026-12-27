import Foundation

public struct Widget: Equatable {
    public enum Kind: String { case metric, list, event, media, toggle, stepper, text }
    public enum Status: String { case live, sample, unavailable }
    public struct Item: Equatable {
        public var id: String, text: String, done: Bool
        public init(_ id: String, _ text: String, done: Bool = false) { self.id = id; self.text = text; self.done = done }
    }
    public struct Action: Equatable {
        public var id: String, label: String, style: String, confirm: String
        /// `style` is normal, primary, danger, plus or minus. A `confirm` question is asked first.
        public init(_ id: String, _ label: String, style: String = "normal", confirm: String = "") {
            self.id = id; self.label = label; self.style = style; self.confirm = confirm
        }
    }
    public var id: String, kind: Kind, icon: String, color: String, title: String, value: String, detail: String
    public var status = Status.live
    public var progress: Double?
    public var items: [Item] = []
    public var actions: [Action] = []
    /// Square RGB565, little endian.
    public var art: Data?
    public var artSize = 0
    /// An event is about to start. Not sent.
    public var soon = false

    public init(_ id: String, _ kind: Kind, icon: String, color: String = "", title: String, value: String = "", detail: String = "") {
        self.id = id; self.kind = kind; self.icon = icon; self.color = color; self.title = title; self.value = value; self.detail = detail
    }

    var fields: JSON {
        var out: JSON = [
            "widget": id, "kind": kind.rawValue, "icon": icon, "color": color, "title": title.clipped(60),
            "value": value.clipped(120), "detail": detail.clipped(120), "status": status.rawValue,
            "items": items.prefix(20).map { ["id": $0.id, "text": $0.text.clipped(70), "done": $0.done] as JSON },
            "actions": actions.prefix(4).map { ["id": $0.id, "label": $0.label.clipped(20), "style": $0.style, "confirm": $0.confirm.clipped(60)] },
        ]
        if let progress, progress.isFinite { out["progress"] = min(max(progress, 0), 1) }
        return out
    }
}

/// A source of widgets. Everything is called on the server queue. Do slow work elsewhere and
/// call `publish` from any thread. To add one, see docs/providers.md.
public protocol Provider: AnyObject {
    var id: String { get }
    func start(_ publish: @escaping (Widget) -> Void, remove: @escaping (String) -> Void)
    /// Call `done` once with nil, or a short reason the action failed.
    func perform(widget: String, action: String, item: String, done: @escaping (String?) -> Void)
    func stop()
}
