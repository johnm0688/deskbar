import Foundation

/// One way to exchange whole messages with a display.
public protocol Wire: AnyObject {
    var onMessage: (Data) -> Void { get set }
    var onClose: () -> Void { get set }
    func send(_ data: Data)
    func close()
}

/// A connected display. Numbers outgoing messages and drops duplicates.
public final class Peer {
    public static let maxFrame = 16 << 10
    public let id: String
    public let paired: Bool
    public internal(set) var info: JSON = [:]
    public internal(set) var layoutProblem = ""
    let wire: Wire
    var heard: Double
    private var sent = 0, received = 0

    init(id: String, paired: Bool, wire: Wire, now: Double) {
        self.id = id; self.paired = paired; self.wire = wire; heard = now
    }

    @discardableResult
    func send(_ type: String, _ fields: JSON = [:]) -> Bool {
        var message = fields
        message["v"] = 1
        message["type"] = type
        message["src"] = "mac"
        message["dev"] = id
        message["seq"] = sent + 1
        message["id"] = "mac-\(sent + 1)"
        message["ts"] = Int(Date().timeIntervalSince1970 * 1000)
        let line = encodeLine(message)
        guard line.count <= Peer.maxFrame else { return false }
        sent += 1
        wire.send(line)
        return true
    }

    enum Check { case ok, duplicate, invalid }
    func check(_ message: JSON) -> Check {
        guard message["v"] as? Int == 1, message["type"] is String, let seq = message["seq"] as? Int else { return .invalid }
        // A paired display may only speak for itself.
        if paired, message["dev"] as? String != id { return .invalid }
        guard seq > received else { return .duplicate }
        received = seq
        return .ok
    }
}
