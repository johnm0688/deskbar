import CryptoKit
import Foundation

/// A signed ESP-IDF application image.
public struct FirmwareImage {
    public let data: Data, version: String, board: String
    public var sha256: String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Reads the description ESP-IDF stores at a fixed place near the start of every image.
    public init?(_ data: Data) {
        let bytes = [UInt8](data.prefix(176))
        guard bytes.count == 176, bytes[0] == 0xE9, Array(bytes[32..<36]) == [0x32, 0x54, 0xCD, 0xAB], data.count <= 8 << 20 else { return nil }
        func text(_ at: Int) -> String { String(decoding: bytes[at..<at + 32].prefix { $0 != 0 }, as: UTF8.self) }
        let project = text(80)
        guard project.hasPrefix("deskbar-") else { return nil }
        self.data = data
        version = text(48)
        board = String(project.dropFirst(8))
    }
}

/// Sends an image one acknowledged piece at a time. The display checks the signature itself.
final class FirmwareTransfer {
    static let piece = 8 << 10
    let image: FirmwareImage
    let device: String
    var report: (Double, String?) -> Void   // progress, and the outcome when finished: "" is success
    private var heard: Double
    private var finished = false

    init(_ image: FirmwareImage, device: String, now: Double, report: @escaping (Double, String?) -> Void) {
        self.image = image; self.device = device; self.report = report; heard = now
    }

    func begin(_ peer: Peer) {
        peer.send("ota_begin", ["size": image.data.count, "sha256": image.sha256, "version": image.version, "board": image.board])
    }

    /// Returns false when the transfer is over.
    func acknowledge(_ message: JSON, _ peer: Peer, now: Double) -> Bool {
        heard = now
        guard message["ok"] as? Bool == true, let next = message["next"] as? Int, (0...image.data.count).contains(next) else {
            return end((message["reason"] as? String ?? "").isEmpty ? "The display refused the update." : message["reason"] as! String)
        }
        if message["done"] as? Bool == true { report(1, ""); finished = true; return false }
        report(Double(next) / Double(image.data.count), nil)
        if next == image.data.count {
            peer.send("ota_end")
        } else {
            let part = image.data[(image.data.startIndex + next)..<(image.data.startIndex + min(next + FirmwareTransfer.piece, image.data.count))]
            peer.send("ota_chunk", ["offset": next, "data": part.base64EncodedString()])
        }
        return true
    }

    @discardableResult
    func end(_ reason: String) -> Bool {
        if !finished { finished = true; report(0, reason) }
        return false
    }
    func expired(_ now: Double) -> Bool { now - heard > 30 }
}
