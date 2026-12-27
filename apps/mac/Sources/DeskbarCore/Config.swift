import Foundation

public struct Tile: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var widget: String
    public var span: Int
    public init(_ widget: String, span: Int = 1) { self.widget = widget; self.span = span }
    enum CodingKeys: String, CodingKey { case widget, span }
}

public struct Page: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var tiles: [Tile]
    public init(_ name: String, _ tiles: [Tile]) { self.name = name; self.tiles = tiles }
    enum CodingKeys: String, CodingKey { case name, tiles }
}

public struct Layout: Codable, Equatable {
    public var revision = 0
    public var pages: [Page]
    public init(revision: Int = 0, pages: [Page]) { self.revision = revision; self.pages = pages }

    public static let standard = Layout(pages: [
        Page("Sessions", [Tile("sessions", span: 2), Tile("clock")]),
        Page("Day", [Tile("calendar"), Tile("tasks"), Tile("focus"), Tile("music")]),
        Page("Home", [Tile("weather"), Tile("home"), Tile("clock"), Tile("controls")]),
    ])
    public static let templates: [(name: String, layout: Layout)] = [
        ("Everything", standard),
        ("Development", Layout(pages: [Page("Sessions", [Tile("sessions", span: 3), Tile("clock")]),
                                       Page("Builds", [Tile("builds", span: 2), Tile("focus"), Tile("tasks")])])),
        ("Day", Layout(pages: [Page("Day", [Tile("calendar", span: 2), Tile("tasks"), Tile("clock")]),
                               Page("Sessions", [Tile("sessions", span: 2), Tile("focus")])])),
        ("Home", Layout(pages: [Page("Home", [Tile("home", span: 2), Tile("weather"), Tile("clock")]),
                                Page("Sessions", [Tile("sessions", span: 2), Tile("controls")])])),
        ("Media", Layout(pages: [Page("Media", [Tile("music", span: 2), Tile("clock")]),
                                 Page("Sessions", [Tile("sessions", span: 2), Tile("focus")])])),
    ]

    /// The same limits the display enforces. Returns nil when valid.
    public func problem() -> String? {
        if !(1...8).contains(pages.count) { return "Use 1 to 8 pages." }
        for page in pages {
            if page.name.isEmpty || page.name.utf8.count > 40 { return "Page names need 1 to 40 characters." }
            if !(1...12).contains(page.tiles.count) { return "“\(page.name)” needs 1 to 12 tiles." }
            for tile in page.tiles {
                if tile.widget.isEmpty || tile.widget.utf8.count > 64 { return "A tile on “\(page.name)” has no source." }
                if !(1...3).contains(tile.span) { return "Tile widths must be 1 to 3." }
            }
            if page.tiles.filter({ $0.widget == "sessions" }).count > 1 { return "“\(page.name)” shows sessions twice." }
        }
        return nil
    }
}

public struct DisplaySettings: Codable, Equatable {
    public var brightness = 100, night_brightness = 30
    public var night_from = 22 * 60, night_to = 7 * 60
    public var idle_minutes = 10
    public var quiet_from = 0, quiet_to = 0
    public var alerts = true, light = false, clock24 = true
    public init() {}

    /// Accepts only known fields with sensible values.
    mutating func merge(_ json: JSON) {
        func int(_ key: String, _ range: ClosedRange<Int>, _ path: WritableKeyPath<DisplaySettings, Int>) {
            if let n = json[key] as? Int, range.contains(n) { self[keyPath: path] = n }
        }
        int("brightness", 10...100, \.brightness); int("night_brightness", 5...100, \.night_brightness)
        int("night_from", 0...1439, \.night_from); int("night_to", 0...1439, \.night_to)
        int("quiet_from", 0...1439, \.quiet_from); int("quiet_to", 0...1439, \.quiet_to)
        int("idle_minutes", 0...240, \.idle_minutes)
        if let b = json["alerts"] as? Bool { alerts = b }
        if let b = json["light"] as? Bool { light = b }
        if let b = json["clock24"] as? Bool { clock24 = b }
    }
}

public struct PairedDevice: Codable, Equatable, Identifiable {
    public var id: String, name: String, board: String
    public var width: Int, height: Int, dpi: Int
    public var port: Int
    public init(id: String, name: String, board: String, width: Int, height: Int, dpi: Int, port: Int) {
        self.id = id; self.name = name; self.board = board
        self.width = width; self.height = height; self.dpi = dpi; self.port = port
    }
}

public struct Config: Codable, Equatable {
    public struct Calendar: Codable, Equatable { public var enabled = false, busyOnly = false; public var hidden: [String] = []; public var remindMinutes = 5 }
    public struct Weather: Codable, Equatable { public var enabled = false; public var place = ""; public var latitude = 0.0, longitude = 0.0 }
    public struct Home: Codable, Equatable { public var enabled = false; public var url = ""; public var entities: [String] = [] }
    public var display = DisplaySettings()
    public var historyHours = 24          // 0 turns history off
    public var hideWhenLocked = true
    public var layout = Layout.standard
    public var deviceLayouts: [String: Layout] = [:]
    public var devices: [PairedDevice] = []
    public var calendar = Calendar()
    public var reminders = false
    public var music = false
    public var weather = Weather()
    public var home = Home()
    public var builds = false
    public var calls = false
    public var follow = Follow()
    public init() {}

    public func layout(for device: String) -> Layout { deviceLayouts[device] ?? layout }

    /// Missing or invalid fields fall back to defaults, so older files keep working.
    public static func load(_ url: URL) -> Config {
        guard let data = try? Data(contentsOf: url), let stored = decodeObject(data) else { return Config() }
        var merged = (try? JSONEncoder().encode(Config())).flatMap(decodeObject) ?? [:]
        for (key, value) in stored {
            var next = merged
            if let old = merged[key] as? JSON, let new = value as? JSON, key != "deviceLayouts" { next[key] = old.merging(new) { $1 } }
            else { next[key] = value }
            if decode(next) != nil { merged = next }
        }
        return decode(merged) ?? Config()
    }
    private static func decode(_ json: JSON) -> Config? {
        (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    }
    public func save(_ url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { writePrivate(data, to: url) }
    }
}
