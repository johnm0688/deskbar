import CryptoKit
import Foundation

/// Pairs a display over USB. The Wi-Fi password and key are sent only after the same code
/// has been confirmed on both sides. Messages are lines starting "@DB " so logs can share the cable.
public final class PairingSession {
    public enum Step: Equatable { case looking, confirm(code: String), waitingForDisplay, sending, done, failed(String) }
    public struct Network { public var ssid: String, password: String, host: String, port: Int
        public init(ssid: String, password: String, host: String, port: Int) { self.ssid = ssid; self.password = password; self.host = host; self.port = port } }

    public private(set) var step = Step.looking { didSet { if step != oldValue { onStep(step) } } }
    public private(set) var device: PairedDevice?
    public let key = randomBytes(32)
    public var onStep: (Step) -> Void = { _ in }
    private let write: (Data) -> Void
    private let network: Network
    private let nonce = randomBytes(16).map { String(format: "%02x", $0) }.joined()
    private var buffer = Data()
    private var userAgreed = false, displayAgreed = false

    public init(network: Network, write: @escaping (Data) -> Void) { self.network = network; self.write = write }

    /// Call once a second until the display answers: it may still be starting.
    public func knock() { if step == .looking { send(["t": "hello", "nonce": nonce]) } }

    public static func code(_ mac: String, _ display: String, _ id: String) -> String {
        let hash = SHA256.hash(data: Data("deskbar-pair|\(mac)|\(display)|\(id)".utf8))
        let n = hash.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06d", n)
        return digits.prefix(3) + " " + digits.suffix(3)
    }

    public func receive(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let start = line.range(of: Data("@DB ".utf8)), let message = decodeObject(Data(line[start.upperBound...])) else { continue }
            handle(message)
        }
        if buffer.count > 8192 { buffer = Data() }
    }

    private func handle(_ m: JSON) {
        switch (m["t"] as? String, step) {
        case ("hello", .looking):
            guard let id = m["id"] as? String, id.range(of: "^[a-z0-9-]{4,40}$", options: .regularExpression) != nil,
                  let other = m["nonce"] as? String, other.count == 32, let board = m["board"] as? String,
                  let width = m["width"] as? Int, let height = m["height"] as? Int, let dpi = m["dpi"] as? Int else {
                step = .failed("This display uses an incompatible version."); return
            }
            device = PairedDevice(id: id, name: ((m["name"] as? String) ?? "Deskbar").clipped(40), board: board,
                                  width: width, height: height, dpi: dpi, port: network.port)
            step = .confirm(code: PairingSession.code(nonce, other, id))
        case ("agree", .confirm), ("agree", .waitingForDisplay):
            displayAgreed = true
            proceed()
        case ("cancel", _):
            if step != .done { step = .failed("Cancelled on the display.") }
        case ("saved", .sending):
            step = .done
        default: break
        }
    }

    public func confirm() {
        guard case .confirm = step else { return }
        userAgreed = true
        step = .waitingForDisplay
        proceed()
    }
    public func cancel() {
        guard step != .done else { return }
        send(["t": "cancel"])
        step = .failed("Cancelled.")
    }
    private func proceed() {
        guard userAgreed, displayAgreed else { return }
        step = .sending
        send(["t": "provision", "ssid": network.ssid, "password": network.password, "host": network.host,
              "port": network.port, "key": key.map { String(format: "%02x", $0) }.joined()])
    }
    private func send(_ m: JSON) { write(Data("@DB ".utf8) + encodeLine(m)) }
}

/// A raw USB serial connection.
public final class SerialPort {
    private let fd: Int32
    private var source: DispatchSourceRead?
    public static func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.wchusbserial") || $0.hasPrefix("cu.SLAB_") }
            .sorted().map { "/dev/" + $0 }
    }
    public init?(_ path: String, queue: DispatchQueue, onData: @escaping (Data) -> Void, onClose: @escaping () -> Void) {
        fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B115200))
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &t)
        // On ESP32 boards these lines select reset and boot mode. Leave both released.
        var lines: Int32 = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(fd, 0x8004746B /* TIOCMBIC */, &lines)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [fd] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { onData(Data(chunk[0..<n])) } else if n == 0 || (errno != EAGAIN && errno != EINTR) { source.cancel(); onClose() }
        }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        source.resume()
        self.source = source
    }
    public func write(_ data: Data) {
        var offset = 0
        for _ in 0..<200 where offset < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, data.count - offset) }
            if n > 0 { offset += n } else { usleep(2000) }
        }
    }
    public func close() { source?.cancel(); source = nil }
}
