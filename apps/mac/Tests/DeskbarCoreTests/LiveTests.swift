import XCTest
@testable import DeskbarCore

/// Real services. Each runs only when its settings are given: see tests/README.md.
final class LiveTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private final class Screen {
        private let lock = NSLock()
        private var widgets: [String: Widget] = [:]
        func attach(_ p: Provider) { p.start({ w in self.lock.withLock { self.widgets[w.id] = w } }, remove: { id in self.lock.withLock { self.widgets[id] = nil } }) }
        subscript(id: String) -> Widget? { lock.withLock { widgets[id] } }
    }
    private func until(_ what: String, seconds: Double = 20, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !check(), Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(check(), what)
    }
    private func act(_ p: Provider, _ widget: String, _ action: String) -> String? {
        let done = expectation(description: action)
        var out: String?
        p.perform(widget: widget, action: action, item: "") { out = $0; done.fulfill() }
        wait(for: [done], timeout: 15)
        return out
    }

    func testHomeAssistant() throws {
        guard let url = environment["DESKBAR_LIVE_HA_URL"], let token = environment["DESKBAR_LIVE_HA_TOKEN"] else { throw XCTSkip("no server given") }
        var c = Config.Home()
        (c.url, c.entities) = (url, ["input_boolean.lamp", "climate.office", "sensor.printer", "lock.door", "light.missing"])
        let screen = Screen(), p = HomeProvider(c, token: token)
        screen.attach(p)
        defer { p.stop() }
        until("connects") { screen["home"]?.value == "Off" }
        XCTAssertNil(act(p, "home", "toggle"))
        until("follows the real state") { screen["home"]?.value == "On" }
        until("reads a sensor") { screen["ha.sensor.printer"]?.value == "42 %" }
        XCTAssertEqual(screen["ha.light.missing"]?.status, .unavailable)
        XCTAssertEqual(screen["ha.lock.door"]?.actions, [])
        XCTAssertNotNil(act(p, "ha.lock.door", "toggle"), "a lock is never opened")
        let was = screen["ha.climate.office"]?.value
        XCTAssertNil(act(p, "ha.climate.office", "up"))
        until("thermostat follows") { screen["ha.climate.office"]?.value != was }

        let wrong = Screen(), q = HomeProvider(c, token: "wrong")
        wrong.attach(q)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(wrong["home"]?.status, .unavailable)
        q.stop()
    }
    func testWeather() throws {
        guard environment["DESKBAR_LIVE_WEB"] != nil else { throw XCTSkip("off") }
        var c = Config.Weather()
        (c.enabled, c.place, c.latitude, c.longitude) = (true, "Greenwich", 51.48, 0)
        let screen = Screen(), p = WeatherProvider(c)
        screen.attach(p)
        defer { p.stop() }
        until("weather arrives") { screen["weather"]?.value.hasSuffix("°") == true }
    }
    func testBuilds() throws {
        guard let folder = environment["DESKBAR_LIVE_REPO"] else { throw XCTSkip("no repository given") }
        let repo = Repo.inspect(folder), screen = Screen()
        let p = BuildsProvider(folders: { [("sample", folder, repo.branch)] }, open: { _ in })
        screen.attach(p)
        defer { p.stop() }
        until("a run arrives", seconds: 40) { screen["builds"].map { $0.status == .live && !$0.value.isEmpty } == true }
        print("builds:", screen["builds"].map { "\($0.title) | \($0.value) | \($0.detail)" } ?? "nothing")
    }
}
