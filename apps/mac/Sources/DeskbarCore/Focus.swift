import Foundation

public struct FocusTimer {
    public var length = 25 * 60.0, remaining = 25 * 60.0
    public var started: Double?
    public var changed: Double = -.infinity

    public func left(_ now: Double) -> Double { max(0, started.map { remaining - (now - $0) } ?? remaining) }

    func fields(_ now: Double) -> JSON {
        ["length_ms": Int(length * 1000), "remaining_ms": Int(left(now) * 1000), "running": started != nil && left(now) > 0,
         "age_ms": changed.isFinite ? min(Int((now - changed) * 1000), Int(Int32.max)) : Int(Int32.max)]
    }

    /// Takes a display's version if it is newer. Returns whether it was used.
    mutating func merge(_ json: JSON, _ now: Double) -> Bool {
        guard let length = json["length_ms"] as? Int, (1000...86_400_000).contains(length),
              let remaining = json["remaining_ms"] as? Int, (0...length).contains(remaining),
              let running = json["running"] as? Bool, let age = json["age_ms"] as? Int, age >= 0 else { return false }
        let when = now - Double(age) / 1000
        guard when > changed else { return false }
        self.length = Double(length) / 1000
        self.remaining = Double(remaining) / 1000
        started = running ? now : nil
        changed = when
        return true
    }
}
