import Foundation

public enum SocketError: Error { case path, alreadyRunning, system(Int32) }

func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw SocketError.path }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

public func connectSocket(_ path: String) -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    guard let result = try? withAddress(path, { connect(fd, $0, $1) }), result == 0 else { close(fd); return nil }
    return fd
}

public final class Connection: Wire {
    let fd: Int32
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private let limit: Int
    public var onMessage: (Data) -> Void = { _ in }
    public var onClose: () -> Void = {}
    private var open = true

    init(fd: Int32, queue: DispatchQueue, limit: Int) {
        self.fd = fd
        self.limit = limit
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var size: Int32 = 256 << 10   // The macOS default is smaller than a full snapshot.
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, 4)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
    }

    func start() { source?.resume() }

    private func read() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0 else { close(); return }
        buffer.append(contentsOf: chunk[0..<n])
        while open, let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            onMessage(line)
        }
        if buffer.count > limit { close() }
    }

    /// Local peers read quickly. One that cannot take a whole frame is dropped.
    public func send(_ data: Data) {
        guard open else { return }
        let sent = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        if sent != data.count { close() }
    }

    public func close() {
        guard open else { return }
        open = false
        source?.cancel()
        source = nil
        onClose()
    }
}

