import Foundation
import MacGlassCore
import Network
import os

/// One browser connection: plain HTTP first, optionally upgraded to a WebSocket.
final class ClientConnection: @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue
    var onMessage: ((WebSocketMessage) -> Void)?
    var onClose: (() -> Void)?
    let peerName: String

    private let controls = OSAllocatedUnfairLock(initialState: false)
    /// Only the most recent iPad may move the mouse.
    var isActiveController: Bool {
        get { controls.withLock { $0 } }
        set { controls.withLock { $0 = newValue } }
    }

    private var buffer = Data()
    private var parser: WebSocketParser?
    private var closed = false
    private let handler: (ClientConnection, HTTPRequest) -> Void

    init(_ connection: NWConnection, peerName: String, queue: DispatchQueue, handler: @escaping (ClientConnection, HTTPRequest) -> Void) {
        self.connection = connection
        self.peerName = peerName
        self.queue = queue
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if done || error != nil { self.close() } else if !self.closed { self.receive() }
        }
    }

    private func consume(_ data: Data) {
        if let parser {
            parser.append(data)
            do {
                while let message = try parser.next() {
                    switch message {
                    case .ping(let payload): send(.pong, payload)
                    case .pong: break
                    case .close: close(); return
                    default: onMessage?(message)
                    }
                }
            } catch { close() }
            return
        }
        buffer.append(data)
        do {
            while let (request, used) = try HTTPRequest.parse(buffer) {
                buffer = Data(buffer.dropFirst(used))
                handler(self, request)
                if parser != nil {
                    let rest = buffer
                    buffer = Data()
                    if !rest.isEmpty { consume(rest) }
                    return
                }
            }
        } catch { close() }
    }

    func upgrade(_ request: HTTPRequest) {
        guard let key = request.headers["sec-websocket-key"] else { return close() }
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(WebSocketWire.acceptValue(for: key))\r\n\r\n"
        parser = WebSocketParser()
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    func respond(_ data: Data) { connection.send(content: data, completion: .contentProcessed { _ in }) }

    func send(_ opcode: WebSocketOpcode, _ payload: Data) {
        guard !closed else { return }
        connection.batch {
            connection.send(content: WebSocketWire.header(opcode, length: payload.count), completion: .contentProcessed { _ in })
            connection.send(content: payload, completion: .contentProcessed { _ in })
        }
    }

    func send(json: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: json) else { return }
        send(.text, d)
    }

    /// Cancelling drops whatever is still on its way out, so a last message needs a moment to get there.
    func close(after seconds: Double) { queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.close() } }

    func close() {
        guard !closed else { return }
        connection.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        onClose?()
        onClose = nil
        onMessage = nil
    }
}

final class Server: @unchecked Sendable {
    enum Mode { case tailnet(certificate: Tailscale.Certificate, port: UInt16), localDemo(port: UInt16) }

    var onSocket: ((ClientConnection, HTTPRequest) -> Void)?
    var statusJSON: (() -> [String: Any])?
    /// Returns nil to refuse the caller, otherwise its display name.
    var authorize: ((String) -> String?)?
    /// The only web origin that may open sockets; blocks other sites from reaching us through the browser.
    var allowedOrigins: Set<String> = []

    private let queue = DispatchQueue(label: "server", qos: .userInteractive)
    private let root: URL
    private var listener: NWListener?
    private var live: [ObjectIdentifier: ClientConnection] = [:]

    init(webRoot: URL) { root = webRoot }

    func start(_ mode: Mode, onReady: @escaping (Bool) -> Void) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        let parameters: NWParameters
        let port: UInt16
        switch mode {
        case .tailnet(let certificate, let p):
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create_with_certificates(certificate.identity, certificate.chain as CFArray)!)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
            parameters = NWParameters(tls: tls, tcp: tcp)
            // A dual-stack NWListener never receives connections that arrive through Tailscale's tunnel (macOS 26.6).
            // IPv4 alone does, and an IPv6 attempt is refused at once, so the browser moves on without waiting.
            (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
            port = p
        case .localDemo(let p):
            parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!)
            port = p
        }
        parameters.allowLocalEndpointReuse = true
        parameters.serviceClass = .interactiveVideo
        do {
            let l: NWListener
            if case .localDemo = mode { l = try NWListener(using: parameters) } else { l = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!) }
            listener = l
            l.newConnectionHandler = { [weak self] c in self?.accept(c, demo: { if case .localDemo = mode { return true } else { return false } }()) }
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: Log.info("server listening on \(port)"); onReady(true)
                case .failed(let e): Log.info("server failed: \(e)"); onReady(false)
                default: break
                }
            }
            l.start(queue: queue)
        } catch {
            Log.info("listener error: \(error)")
            onReady(false)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.live.values.forEach { $0.close() }
        }
    }

    private func accept(_ connection: NWConnection, demo: Bool) {
        guard case .hostPort(let host, _) = connection.endpoint else { return connection.cancel() }
        let address = "\(host)".split(separator: "%").first.map(String.init) ?? ""
        if demo { return begin(connection, name: "demo") }
        // Anything that is not from the tailnet is dropped before a single byte is read.
        guard AccessPolicy.isTailnetAddress(address) else { return connection.cancel() }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let name = self?.authorize?(address)
            self?.queue.async {
                guard let name else { Log.info("refused \(address)"); return connection.cancel() }
                self?.begin(connection, name: name)
            }
        }
    }

    private func begin(_ connection: NWConnection, name: String) {
        let c = ClientConnection(connection, peerName: name, queue: queue) { [weak self] c, r in self?.route(c, r) }
        let id = ObjectIdentifier(c)
        live[id] = c
        c.onClose = { [weak self] in self?.live[id] = nil }
        c.start()
    }

    private func route(_ c: ClientConnection, _ r: HTTPRequest) {
        if r.isWebSocketUpgrade {
            guard let origin = r.headers["origin"], allowedOrigins.contains(origin) else {
                Log.info("refused socket from origin \(r.headers["origin"] ?? "none")")
                return c.close()
            }
            c.upgrade(r)
            let id = ObjectIdentifier(c)
            onSocket?(c, r)
            let previous = c.onClose
            c.onClose = { [weak self] in self?.live[id] = nil; previous?() }
            return
        }
        guard r.method == "GET" || r.method == "HEAD" else {
            return c.respond(HTTPResponse.make(status: 405, reason: "Method Not Allowed"))
        }
        if r.path == "/status" {
            let body = (try? JSONSerialization.data(withJSONObject: statusJSON?() ?? [:])) ?? Data()
            return c.respond(HTTPResponse.make(status: 200, reason: "OK", headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")], body: body))
        }
        guard let file = HTTPResponse.resolve(path: r.path, root: root), let body = try? Data(contentsOf: file) else {
            return c.respond(HTTPResponse.make(status: 404, reason: "Not Found"))
        }
        let headers = [("Content-Type", HTTPResponse.contentType(forPath: file.path)), ("Cache-Control", "no-cache"),
                       ("Content-Security-Policy", "default-src 'self'; connect-src 'self' wss: https:; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'"),
                       ("X-Content-Type-Options", "nosniff")]
        c.respond(HTTPResponse.make(status: 200, reason: "OK", headers: headers, body: body))
    }
}
