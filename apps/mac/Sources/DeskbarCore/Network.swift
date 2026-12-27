import Foundation
import Network

/// A WebSocket message stream over an authenticated TLS connection.
final class NetworkWire: Wire {
    var onMessage: (Data) -> Void = { _ in }
    var onClose: () -> Void = {}
    private let connection: NWConnection
    private var open = true, queued = 0

    init(_ connection: NWConnection, queue: DispatchQueue, ready: @escaping (NetworkWire) -> Void) {
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: if let self { ready(self); self.receive() }
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, self.open else { return }
            let kind = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            guard error == nil, let data, kind?.opcode != .close, data.count <= Peer.maxFrame else { self.close(); return }
            if kind?.opcode == .text || kind?.opcode == .binary { self.onMessage(data) }
            if self.open { self.receive() }
        }
    }

    func send(_ data: Data) {
        guard open else { return }
        // A display that cannot keep up is dropped. It reconnects and gets the current state.
        queued += data.count
        guard queued <= 512 << 10 else { close(); return }
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: data, contentContext: context, completion: .contentProcessed { [weak self] error in
            self?.queued -= data.count
            if error != nil { self?.close() }
        })
    }

    func close() { finish(); connection.cancel() }
    private func finish() {
        guard open else { return }
        open = false
        onClose()
    }
}

/// One TLS listener for one paired display. The display's own key is the only one it accepts,
/// so a connection here is always that display, and removing the listener revokes it.
final class DeviceListener {
    static let service = "_deskbar._tcp"
    private let listener: NWListener
    private(set) var failure: String?

    init(device: PairedDevice, key: Data, queue: DispatchQueue, loopbackOnly: Bool,
         ready: @escaping (NetworkWire) -> Void) throws {
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        func dispatch(_ data: Data) -> __DispatchData { data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData }
        sec_protocol_options_add_pre_shared_key(options, dispatch(key), dispatch(Data(device.id.utf8)))
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = true
        socket.maximumMessageSize = Peer.maxFrame
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: device.port)) else { throw SocketError.path }
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: port)
            // Lets the display find this Mac if its address changes. Finding it grants nothing.
            listener.service = .init(name: "deskbar-" + device.id, type: DeviceListener.service)
        }
        var held: [ObjectIdentifier: NetworkWire] = [:]
        listener.newConnectionHandler = { connection in
            // Bound the number of unauthenticated attempts.
            guard held.count < 4 else { connection.cancel(); return }
            let wire = NetworkWire(connection, queue: queue) { wire in
                held[ObjectIdentifier(wire)] = nil
                ready(wire)
            }
            let id = ObjectIdentifier(wire)
            held[id] = wire
            queue.asyncAfter(deadline: .now() + 5) { held.removeValue(forKey: id)?.close() }
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.failure = "\(error)" }
        }
        listener.start(queue: queue)
    }
    func stop() { listener.cancel() }
}
