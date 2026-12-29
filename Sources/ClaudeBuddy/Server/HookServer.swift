import Foundation
import Network

/// Minimal HTTP/1.1 server bound to 127.0.0.1 only.
///
///   POST /event     hook JSON body → 204. Optional headers describe the terminal (see TerminalInfo):
///                   X-ITerm-Session-Id, X-Term-Program, X-Terminal-Bundle-Id, X-TTY, X-WezTerm-Pane,
///                   X-Cmux-Surface-Id
///   GET  /health    "ok", so scripts can check the app is running
///   GET  /sessions  read-only JSON summary of tracked sessions
///   GET  /state     compact JSON of what the buddy shows, for status bars
///   GET  /events    the same JSON as Server-Sent Events: on connect, then on every change
///   POST /status    context and cost from the status line bridge (StatusUpdate) → 204
///   POST /approve   a permission prompt to approve from the buddy (ApprovalRequest, opt-in): held open
///                   until you answer → 200 {"decision":"allow"|"deny"}, or 204 for "no decision"
///
/// The full protocol is in docs/PROTOCOL.md.
///
/// Requests from web pages are refused: a browser always sends Origin on cross-site POSTs and
/// can't send `Content-Type: application/json` without a preflight, which we don't answer.
/// Unchecked: all connection work (and `streams`, `held`, `lastState`, `keepalive`) runs on `queue`;
/// `listener` is only touched from `start`/`stop`.
final class HookServer: @unchecked Sendable {
    private static let maxHeaderBytes = 16 * 1024
    private static let maxBodyBytes = 256 * 1024
    private static let connectionTimeout: TimeInterval = 5
    /// GET /events clients beyond this get a 503; each one is a connection held open.
    static let maxStreams = 8
    /// A comment line every so often keeps idle streams from being dropped by clients and proxies.
    private static let keepaliveInterval: TimeInterval = 30

    struct Handlers {
        var event: @MainActor (HookEvent) -> Void
        var sessions: @MainActor () -> Data
        /// Compact JSON for GET /state and each GET /events message.
        var state: @MainActor () -> Data
        /// The listener could not start or stopped (e.g. the port is taken). Called on the main actor.
        var failure: @MainActor (String) -> Void
        /// POST /status: a session's context and cost, from the status line bridge.
        var status: @MainActor (StatusUpdate) -> Void = { _ in }
        /// POST /approve: answer through `reply`, once, whenever you like (the connection is held), or
        /// not at all if the connection closes first. The default declines at once.
        var approve: @MainActor (ApprovalRequest, ApprovalReply) -> Void = { _, reply in reply.send(nil) }
    }

    private let port: UInt16
    private let handlers: Handlers
    private let queue = DispatchQueue(label: "claude-buddy.hook-server")
    private var listener: NWListener?
    /// Open GET /events connections.
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    /// POST /approve connections waiting for an answer.
    private var held: [ObjectIdentifier: NWConnection] = [:]
    /// The last state pushed to the streams, so an unchanged state isn't sent again.
    private var lastState: Data?
    private var keepalive: DispatchSourceTimer?

    init(port: UInt16, handlers: Handlers) {
        self.port = port
        self.handlers = handlers
    }

    func start() throws {
        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.stateUpdateHandler = { [port, handlers] state in
            guard case .failed(let error) = state else { return }
            let message: String
            if case .posix(.EADDRINUSE) = error {
                message = "Port \(port) is already in use"
            } else {
                message = "Server on port \(port) failed: \(error)"
            }
            NSLog("Claude Buddy: \(message)")
            Task { @MainActor in handlers.failure(message) }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            for connection in streams.values { connection.cancel() }
            streams = [:]
            // The hooks waiting on an answer get none, which leaves the decision to the terminal.
            for connection in held.values { connection.cancel() }
            updateKeepalive()
        }
    }

    /// Sends the state to every GET /events client, unless it's the same as the last one sent.
    /// Called on the main actor whenever the sessions or the buddy change (debounced by the caller).
    func publish(_ state: Data) {
        queue.async { [self] in
            guard state != lastState else { return }
            lastState = state
            let message = Self.sseMessage(state)
            for connection in streams.values { send(message, toStream: connection) }
        }
    }

    /// A port that's free on 127.0.0.1 right now, from the kernel (binding port 0 picks an unused
    /// one in the ephemeral range, 49152–65535 on macOS, so always within the hook's 1024–65535).
    static func freePort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        let port = UInt16(bigEndian: addr.sin_port)
        return ok && port >= 1024 ? port : nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.connectionTimeout) { [weak self] in
            // Event streams and held approvals stay open until the client goes away (or is answered).
            guard let self else { return }
            let id = ObjectIdentifier(connection)
            if self.streams[id] == nil, self.held[id] == nil { connection.cancel() }
        }
        receive(on: connection, buffer: Data(), sentContinue: false)
    }

    private func receive(on connection: NWConnection, buffer: Data, sentContinue: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            switch Self.parse(buffer) {
            case .complete(let request):
                self.process(request, on: connection)
            case .incomplete(let expectsContinue) where !isComplete && error == nil:
                // curl waits for "100 Continue" before sending bodies over 1 KB unless told otherwise.
                if expectsContinue && !sentContinue {
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                }
                self.receive(on: connection, buffer: buffer, sentContinue: sentContinue || expectsContinue)
            case .tooLarge:
                self.respond(on: connection, status: "413 Payload Too Large")
            default:
                self.respond(on: connection, status: "400 Bad Request")
            }
        }
    }

    private func process(_ request: Request, on connection: NWConnection) {
        let handlers = handlers
        switch Self.route(request) {
        case .reject(let status):
            respond(on: connection, status: status)
        case .health:
            respond(on: connection, status: "200 OK", body: Data("ok".utf8))
        case .sessions:
            Task { @MainActor in
                let body = handlers.sessions()
                self.queue.async { self.respond(on: connection, status: "200 OK", body: body, type: "application/json") }
            }
        case .state:
            Task { @MainActor in
                let body = handlers.state()
                self.queue.async { self.respond(on: connection, status: "200 OK", body: body, type: "application/json") }
            }
        case .events:
            openStream(on: connection)
        case .event(let event):
            Task { @MainActor in handlers.event(event) }
            respond(on: connection, status: "204 No Content")
        case .status(let update):
            Task { @MainActor in handlers.status(update) }
            respond(on: connection, status: "204 No Content")
        case .approve(let approval):
            hold(approval, on: connection)
        }
    }

    enum Route {
        case health, sessions, state, events
        case event(HookEvent)
        case status(StatusUpdate)
        case approve(ApprovalRequest)
        /// Answer with this status and no body.
        case reject(String)
    }

    /// What to do with a request. Pure, so the rules can be tested without a connection.
    static func route(_ request: Request) -> Route {
        if request.headers["origin"] != nil { return .reject("403 Forbidden") }
        switch (request.method, request.path) {
        case ("GET", "/health"): return .health
        case ("GET", "/sessions"): return .sessions
        case ("GET", "/state"): return .state
        case ("GET", "/events"): return .events
        case ("POST", "/event"):
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return .reject("415 Unsupported Media Type")
            }
            guard var event = try? JSONDecoder().decode(HookEvent.self, from: request.body),
                  !event.sessionId.isEmpty, event.sessionId.count <= 256, !event.hookEventName.isEmpty else {
                return .reject("400 Bad Request")
            }
            event.terminal = TerminalInfo(headers: request.headers)
            return .event(event)
        case ("POST", "/status"):
            // The same rules as /event: JSON only, so a web page can't send one without a preflight.
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return .reject("415 Unsupported Media Type")
            }
            guard let update = try? JSONDecoder().decode(StatusUpdate.self, from: request.body), update.isValid else {
                return .reject("400 Bad Request")
            }
            return .status(update)
        case ("POST", "/approve"):
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return .reject("415 Unsupported Media Type")
            }
            guard let approval = try? JSONDecoder().decode(ApprovalRequest.self, from: request.body), approval.isValid else {
                return .reject("400 Bad Request")
            }
            return .approve(approval)
        default:
            return .reject("404 Not Found")
        }
    }

    // MARK: - Held approvals

    /// Keeps the connection open for the answer. It ends with the answer (200 with the decision, or 204),
    /// or when the client hangs up first (its hook was stopped), which tells the app to drop the card.
    private func hold(_ approval: ApprovalRequest, on connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard held.count < ApprovalCenter.maxPending * 2 else {
            return respond(on: connection, status: "503 Service Unavailable")
        }
        held[id] = connection
        let reply = ApprovalReply { [weak self] decision in
            self?.queue.async {
                guard let self, let connection = self.held.removeValue(forKey: id) else { return }
                if let decision {
                    self.respond(on: connection, status: "200 OK", body: Data(#"{"decision":"\#(decision.rawValue)"}"#.utf8),
                                 type: "application/json")
                } else {
                    self.respond(on: connection, status: "204 No Content")
                }
            }
        }
        watchForClose(held: connection, reply: reply)
        let handlers = handlers
        Task { @MainActor in handlers.approve(approval, reply) }
    }

    /// The hook sends nothing after its request; reading only tells us when it hangs up.
    private func watchForClose(held connection: NWConnection, reply: ApprovalReply) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self else { return }
            if isComplete || error != nil {
                self.held[ObjectIdentifier(connection)] = nil
                connection.cancel()
                reply.connectionClosed()
            } else {
                self.watchForClose(held: connection, reply: reply)
            }
        }
    }

    // MARK: - Event streams

    /// Starts a GET /events response: headers, then the current state, then a message per change.
    private func openStream(on connection: NWConnection) {
        guard streams.count < Self.maxStreams else { return respond(on: connection, status: "503 Service Unavailable") }
        let id = ObjectIdentifier(connection)
        streams[id] = connection
        updateKeepalive()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.closeStream(connection)
            default: break
            }
        }
        // No Content-Length: the body is the stream, and ends when either side closes.
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        send(Data(head.utf8), toStream: connection)
        watchForClose(connection)
        let handlers = handlers
        Task { @MainActor in
            let state = handlers.state()
            self.queue.async {
                guard self.streams[id] != nil else { return }
                self.send(Self.sseMessage(state), toStream: connection)
            }
        }
    }

    /// The client never sends anything after its request; reading only tells us when it hangs up.
    private func watchForClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self else { return }
            if isComplete || error != nil {
                self.closeStream(connection)
            } else {
                self.watchForClose(connection)
            }
        }
    }

    private func send(_ data: Data, toStream connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.closeStream(connection) }
        })
    }

    private func closeStream(_ connection: NWConnection) {
        guard streams.removeValue(forKey: ObjectIdentifier(connection)) != nil else { return }
        connection.cancel()
        updateKeepalive()
    }

    /// Runs the keepalive timer only while there are streams to keep alive.
    private func updateKeepalive() {
        if streams.isEmpty {
            keepalive?.cancel()
            keepalive = nil
        } else if keepalive == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.keepaliveInterval, repeating: Self.keepaliveInterval)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                for connection in self.streams.values { self.send(Self.keepaliveComment, toStream: connection) }
            }
            timer.resume()
            keepalive = timer
        }
    }

    /// One SSE message: the JSON on a single `data:` line (JSONSerialization escapes newlines in strings).
    static func sseMessage(_ json: Data) -> Data {
        var message = Data("data: ".utf8)
        message.append(json)
        message.append(Data("\n\n".utf8))
        return message
    }

    static let keepaliveComment = Data(": keepalive\n\n".utf8)

    private func respond(on connection: NWConnection, status: String, body: Data = Data(), type: String = "text/plain") {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: - Parsing

    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    enum ParseResult {
        case incomplete(expectsContinue: Bool)
        case complete(Request)
        case invalid
        case tooLarge
    }

    static func parse(_ data: Data) -> ParseResult {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHeaderBytes ? .tooLarge : .incomplete(expectsContinue: false)
        }
        guard headerEnd.lowerBound <= maxHeaderBytes,
              let head = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return .invalid }

        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return .invalid }
        guard length <= maxBodyBytes else { return .tooLarge }

        let bodyStart = headerEnd.upperBound
        guard data.endIndex - bodyStart >= length else {
            return .incomplete(expectsContinue: headers["expect"]?.lowercased() == "100-continue")
        }
        return .complete(Request(method: String(requestLine[0]),
                                 path: String(requestLine[1]),
                                 headers: headers,
                                 body: data.subdata(in: bodyStart..<bodyStart + length)))
    }
}
