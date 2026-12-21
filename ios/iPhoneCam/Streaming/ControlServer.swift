import Foundation
import Network

/// Servidor TCP del canal de control (ver `ControlCommand` y `ControlState`).
/// Si falla, el video sigue funcionando: solo se pierde el control desde la PC.
final class ControlServer {
    private final class Client {
        let connection: NWConnection
        var buffer = LineBuffer()
        var isReady = false

        init(_ connection: NWConnection) {
            self.connection = connection
        }
    }

    private static let maxClients = 4

    /// Se llaman en la cola interna. Asignar antes de `start`.
    var onCommand: ((ControlCommand) -> Void)?
    var onListening: ((UInt16) -> Void)?

    private let port: NWEndpoint.Port
    private let queue = DispatchQueue(label: "iphonecam.control.server")

    // Solo se tocan en `queue` (o antes de `start`).
    private var listener: NWListener?
    private var clients: [Client] = []
    private var lastState: Data?

    /// `port: 0` elige un puerto libre (para tests).
    init(port: UInt16) {
        self.port = port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any
    }

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters, on: port)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                self?.onListening?(listener?.port?.rawValue ?? 0)
            case .failed(let error):
                NSLog("Control: %@", error.localizedDescription)
                listener?.cancel()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.clients.forEach { $0.connection.cancel() }
            self.clients = []
        }
    }

    func publish(_ state: ControlState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        queue.async {
            guard data != self.lastState else { return }
            self.lastState = data
            self.clients.filter(\.isReady).forEach { self.send(data, to: $0) }
        }
    }

    // MARK: - Privado (en `queue`)

    private func accept(_ connection: NWConnection) {
        if clients.count >= Self.maxClients {
            drop(clients[0])
        }
        let client = Client(connection)
        clients.append(client)
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .ready:
                client.isReady = true
                if let lastState = self.lastState { self.send(lastState, to: client) }
            case .failed, .cancelled:
                self.drop(client)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(from: client)
    }

    private func receive(from client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak client] data, _, isComplete, error in
            guard let self, let client else { return }
            if let data {
                guard let lines = client.buffer.append(data) else { return self.drop(client) }
                lines.forEach { self.handle($0, from: client) }
            }
            if isComplete || error != nil {
                self.drop(client)
            } else {
                self.receive(from: client)
            }
        }
    }

    private func handle(_ line: Data, from client: Client) {
        do {
            onCommand?(try JSONDecoder().decode(ControlCommand.self, from: line))
        } catch {
            send(Data(#"{"error":"comando no válido"}"#.utf8), to: client)
        }
    }

    private func send(_ data: Data, to client: Client) {
        client.connection.send(content: data + [0x0A], completion: .contentProcessed { _ in })
    }

    private func drop(_ client: Client) {
        clients.removeAll { $0 === client }
        client.connection.cancel()
    }
}
