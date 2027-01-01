import Foundation
import Network

actor APIServer {
    private var listener: NWListener?

    /// The stored setting is a plain Int; 0 (unset) or anything outside UInt16
    /// falls back to the default instead of trapping.
    static func port(stored: Int) -> UInt16 {
        guard let port = UInt16(exactly: stored), port != 0 else { return 7799 }
        return port
    }

    func start(
        port: UInt16,
        token: String,
        database: AppDatabase,
        enhanceTrigger: @escaping @Sendable (String) -> Void,
        workspace: WorkspaceAPI? = nil, workspaceToken: String? = nil,
        onFailure: @escaping @Sendable (Error) -> Void = { _ in }
    ) throws {
        stopListener()

        // An existing integration must never acquire workspace privileges.
        let enabled = workspaceToken?.isEmpty == false && workspaceToken != token ? workspace : nil
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port) ?? 7799)

        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            Self.handle(
                connection: connection,
                token: token,
                database: database,
                enhanceTrigger: enhanceTrigger, workspace: enabled, workspaceToken: enabled == nil ? nil : workspaceToken)
        }
        // Bind errors such as a port already in use arrive here, not as a throw.
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                onFailure(error)
            }
        }
        listener.start(queue: DispatchQueue(label: "com.zertyn.granipa.api"))
        self.listener = listener
    }

    func stop() {
        stopListener()
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
    }

    private static let connectionQueue = DispatchQueue(
        label: "com.zertyn.granipa.api.conn", qos: .utility, attributes: .concurrent)

    private static func handle(
        connection: NWConnection,
        token: String,
        database: AppDatabase,
        enhanceTrigger: @escaping @Sendable (String) -> Void,
        workspace: WorkspaceAPI?, workspaceToken: String?
    ) {
        connection.start(queue: connectionQueue)
        let timer = DispatchSource.makeTimerSource(queue: connectionQueue)
        timer.schedule(deadline: .now() + .seconds(15))
        timer.setEventHandler { [weak connection] in
            connection?.cancel()
        }
        timer.resume()
        receive(connection: connection, buffer: Data(), cachedHeader: nil) { request in
            timer.cancel()
            Task {
                let response: HTTPResponse
                if let request {
                    response = await APIRouter.handle(
                        request, token: token, database: database, enhanceTrigger: enhanceTrigger,
                        workspace: workspace, workspaceToken: workspaceToken)
                } else {
                    response = .error(400, "Malformed request.")
                }
                connection.send(
                    content: response.serialize(),
                    completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private static func receive(
        connection: NWConnection,
        buffer: Data,
        cachedHeader: (bodyOffset: Int, contentLength: Int)?,
        completion: @escaping @Sendable (HTTPRequest?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            data, _, isComplete, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if buffer.count > 4 << 20 || error != nil {
                completion(nil)
                return
            }
            var header = cachedHeader
            if header == nil, let headerEnd = HTTPRequest.headerEndRange(in: buffer) {
                let expectedBody = max(
                    0,
                    HTTPRequest.contentLength(
                        fromHeaderData: buffer[buffer.startIndex..<headerEnd.lowerBound]))
                let bodyOffset = buffer.distance(from: buffer.startIndex, to: headerEnd.upperBound)
                header = (bodyOffset, expectedBody)
            }
            if let header {
                let received = buffer.count - header.bodyOffset
                if received >= header.contentLength {
                    completion(HTTPRequest.parse(buffer))
                    return
                }
            }
            if isComplete {
                completion(nil)
                return
            }
            receive(
                connection: connection, buffer: buffer, cachedHeader: header,
                completion: completion)
        }
    }
}
