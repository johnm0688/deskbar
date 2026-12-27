import XCTest
@testable import DeskbarCore

final class EngineTests: XCTestCase {
    var time = 100.0
    var engine: Engine!
    var replies: [String?] = []

    override func setUp() {
        time = 100; replies = []
        engine = Engine(policy: Policy(url: nil), now: { [unowned self] in self.time })
        engine.displays = 1
        engine.policy.add("npm test", folder: "/w/app")
    }

    @discardableResult
    func send(_ name: String, session: String = "a", cwd: String = "/w/app", _ extra: JSON = [:]) -> String? {
        var event: JSON = ["hook_event_name": name, "session_id": session, "cwd": cwd]
        event.merge(extra) { $1 }
        return engine.handle(event) { self.replies.append($0.map { String(decoding: $0, as: UTF8.self) }) }
    }
    func bash(_ command: String, id: String = "t1") -> JSON {
        ["tool_name": "Bash", "tool_input": ["command": command], "tool_use_id": id]
    }
    func state(_ session: String = "a") -> SessionState? { engine.sessions["claude:local:\(session)"]?.state }

    func testAllowOnceOnlyOnce() {
        let id = send("PermissionRequest", bash("npm test"))!
        XCTAssertEqual(state(), .awaitingDecision)
        XCTAssertNil(engine.decide(request: id, choice: "allow"))
        XCTAssertNotNil(engine.decide(request: id, choice: "deny"))
        XCTAssertEqual(replies.count, 1)
        XCTAssertTrue(replies[0]!.contains(#""behavior":"allow""#))
    }

    func testDeny() {
        let id = send("PermissionRequest", bash("rm -rf build"))!
        XCTAssertNil(engine.decide(request: id, choice: "deny"))
        XCTAssertTrue(replies[0]!.contains(#""behavior":"deny""#))
        XCTAssertEqual(state(), .denied)
    }

    func testUnlistedCommandCannotBeAllowed() {
        for command in ["npm test --x", "npm test; rm x", "npm test\nrm x", "sudo npm test", "npm  test"] {
            let id = send("PermissionRequest", bash(command, id: command))!
            XCTAssertNotNil(engine.decide(request: id, choice: "allow"), command)
        }
        let other = send("PermissionRequest", session: "b", cwd: "/x/app", bash("npm test"))!
        XCTAssertNotNil(engine.decide(request: other, choice: "allow"), "same folder name, different path")
        var extra = bash("npm test", id: "z")
        extra["tool_input"] = ["command": "npm test", "dangerouslyDisableSandbox": true]
        XCTAssertNotNil(engine.decide(request: send("PermissionRequest", extra)!, choice: "allow"))
        XCTAssertTrue(replies.isEmpty)
    }

    func testExpiryReturnsToMac() {
        let id = send("PermissionRequest", bash("npm test"))!
        time += Engine.holdSeconds
        XCTAssertNotNil(engine.decide(request: id, choice: "allow"))
        XCTAssertEqual(replies, [nil])
        XCTAssertEqual(state(), .awaitingMac)
    }

    func testNoDisplayNeverWaits() {
        engine.displays = 0
        XCTAssertNil(send("PermissionRequest", bash("npm test")))
        XCTAssertEqual(replies, [nil])
    }

    func testDisplayLossReturnsEverything() {
        send("PermissionRequest", bash("npm test"))
        send("PermissionRequest", session: "b", bash("npm test"))
        engine.displays = 0
        engine.displayLost()
        XCTAssertEqual(replies, [nil, nil])
    }

    func testMacAnsweringFirstClosesRequest() {
        let id = send("PermissionRequest", bash("npm test"))!
        send("PostToolUse", bash("npm test"))
        XCTAssertNotNil(engine.decide(request: id, choice: "deny"))
        XCTAssertEqual(replies, [nil, nil])
        XCTAssertEqual(state(), .working)
    }

    func testSessionsStaySeparate() {
        let a = send("PermissionRequest", bash("npm test"))!
        send("Stop", session: "b")
        XCTAssertEqual(state("a"), .awaitingDecision)
        XCTAssertEqual(state("b"), .finished)
        XCTAssertNil(engine.decide(request: a, choice: "deny"))
        XCTAssertEqual(state("b"), .finished)
    }

    func testQueuedRequestsInOneSession() {
        let a = send("PermissionRequest", bash("npm test", id: "1"))!
        let b = send("PermissionRequest", bash("ls", id: "2"))!
        XCTAssertNil(engine.decide(request: a, choice: "allow"))
        XCTAssertEqual(state(), .awaitingDecision)
        XCTAssertNil(engine.decide(request: b, choice: "deny"))
        XCTAssertEqual(state(), .denied)
    }

    func testQuestion() {
        let q: JSON = ["question": "Which tests?", "multiSelect": false,
                       "options": [["label": "All"], ["label": "Recipe"]]]
        let id = send("PreToolUse", ["tool_name": "AskUserQuestion", "tool_input": ["questions": [q]]])!
        XCTAssertNotNil(engine.decide(request: id, choice: "option:5"))
        XCTAssertNotNil(engine.decide(request: id, choice: "allow"))
        XCTAssertNil(engine.decide(request: id, choice: "option:1"))
        XCTAssertTrue(replies[0]!.contains(#""answers":{"Which tests?":"Recipe"}"#))
        var multi = q; multi["multiSelect"] = true
        XCTAssertNil(send("PreToolUse", ["tool_name": "AskUserQuestion", "tool_input": ["questions": [multi]]]))
        XCTAssertEqual(state(), .awaitingMac)
    }

    func testOnlyRealTestResultsAreReported() {
        send("UserPromptSubmit"); send("PreToolUse", bash("npm test"))
        send("PostToolUse", bash("npm test")); send("Stop")
        XCTAssertEqual(engine.sessions.values.first?.activity, "Tests passed")
        send("UserPromptSubmit"); send("PostToolUse", bash("npm test || true")); send("Stop")
        XCTAssertEqual(engine.sessions.values.first?.activity, "Turn finished")
        send("UserPromptSubmit"); send("PostToolUseFailure", bash("npm test")); send("Stop")
        XCTAssertEqual(state(), .failed)
    }

    func testMalformedEventsAndLargeSnapshot() {
        XCTAssertNil(engine.handle([:]) { self.replies.append($0 == nil ? nil : "x") })
        XCTAssertEqual(replies, [nil])
        for n in 0..<60 {
            send("PermissionRequest", session: "s\(n)", cwd: "/" + String(repeating: "é", count: 300), bash(String(repeating: "x", count: 5000)))
        }
        XCTAssertLessThan(encodeLine(engine.snapshot()).count, 16 << 10)
        XCTAssertLessThanOrEqual(engine.sessions.count, 40)
    }
}
