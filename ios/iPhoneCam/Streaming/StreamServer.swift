import Foundation
import Network

/// Servidor TCP que envía H.264 Annex B crudo a un único cliente (el receptor de Linux).
///
/// - Un cliente a la vez: si llega uno nuevo, reemplaza al anterior (útil cuando el
///   receptor se reconecta y la conexión vieja quedó colgada).
/// - Al conectarse un cliente se descartan frames hasta el próximo keyframe, para que el
///   decodificador siempre empiece con SPS/PPS + IDR.
/// - Si la red no da abasto (bytes pendientes > `maxPendingBytes`) se descartan frames
///   hasta el siguiente keyframe en lugar de acumular latencia.
final class StreamServer {
    enum Event: Equatable {
        case listening(UInt16)
        case clientConnected(String)
        case clientDisconnected
        case failed(String)
    }

    /// Se llaman en la cola interna del servidor.
    var onEvent: ((Event) -> Void)?
    var onClientConnected: (() -> Void)?

    var hasClient: Bool { clientReady.get() }

    private let requestedPort: NWEndpoint.Port
    private let maxPendingBytes: Int
    private let queue = DispatchQueue(label: "iphonecam.stream.server")
    private let clientReady = Locked(false)

    // Solo se tocan en `queue` (o antes de `start`).
    private var listener: NWListener?
    private var connection: NWConnection?
    private var pendingBytes = 0
    private var waitingForKeyframe = true

    /// `port: 0` elige un puerto libre (para tests).
    init(port: UInt16, maxPendingBytes: Int = 2_000_000) {
        requestedPort = port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any
        self.maxPendingBytes = maxPendingBytes
    }

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters, on: requestedPort)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onEvent?(.listening(listener?.port?.rawValue ?? 0))
            case .failed(let error):
                self.onEvent?(.failed(error.localizedDescription))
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
            self.connection?.cancel()
            self.connection = nil
            self.clientReady.set(false)
        }
    }

    /// Encola un frame Annex B. Seguro de llamar desde cualquier hilo.
    func send(_ data: Data, isKeyframe: Bool) {
        queue.async {
            guard let connection = self.connection, self.clientReady.get() else { return }
            if self.waitingForKeyframe && !isKeyframe { return }
            if self.pendingBytes > self.maxPendingBytes {
                self.waitingForKeyframe = true
                return
            }
            self.waitingForKeyframe = false
            self.pendingBytes += data.count
            connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
                guard let self, let connection, connection === self.connection else { return }
                self.pendingBytes -= data.count
                if error != nil { self.drop(connection) }
            })
        }
    }

    // MARK: - Privado (en `queue`)

    private func accept(_ newConnection: NWConnection) {
        connection?.cancel()
        connection = newConnection
        pendingBytes = 0
        waitingForKeyframe = true
        clientReady.set(false)

        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self, let newConnection, newConnection === self.connection else { return }
            switch state {
            case .ready:
                self.clientReady.set(true)
                self.onEvent?(.clientConnected(Self.describe(newConnection.endpoint)))
                self.onClientConnected?()
            case .failed, .cancelled, .waiting:
                self.drop(newConnection)
            default:
                break
            }
        }
        newConnection.start(queue: queue)
        receiveLoop(newConnection)
    }

    /// El receptor no manda nada; leer sirve para detectar cuándo cierra la conexión.
    private func receiveLoop(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] _, _, isComplete, error in
            guard let self, let connection else { return }
            if isComplete || error != nil {
                self.drop(connection)
            } else {
                self.receiveLoop(connection)
            }
        }
    }

    private func drop(_ dropped: NWConnection) {
        guard dropped === connection else { return }
        connection = nil
        clientReady.set(false)
        dropped.cancel()
        onEvent?(.clientDisconnected)
    }

    static func describe(_ endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, _) = endpoint {
            switch host {
            case .ipv4(let address):
                return address.isLoopback ? "USB" : "\(address)"
            case .ipv6(let address):
                if address.isLoopback || address.asIPv4?.isLoopback == true { return "USB" }
                return address.asIPv4.map { "\($0)" } ?? "\(address)"
            case .name(let name, _):
                return name
            @unknown default:
                break
            }
        }
        return "\(endpoint)"
    }
}
