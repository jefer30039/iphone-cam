import AVFoundation
import Observation
import UIKit

/// Une cámara → codificador → servidor y expone el estado a la UI.
/// Todas las propiedades observables se modifican en el hilo principal.
@Observable
final class StreamController {
    enum Status: Equatable {
        case idle
        case starting
        case waiting
        case connected(String)
        case error(String)

        var text: String {
            switch self {
            case .idle: return "Detenido"
            case .starting: return "Iniciando…"
            case .waiting: return "Esperando a la PC…"
            case .connected(let peer): return "Transmitiendo (\(peer))"
            case .error(let message): return "Error: \(message)"
            }
        }
    }

    static let port: UInt16 = 5000

    private(set) var status: Status = .idle
    private(set) var isStreaming = false
    private(set) var resolution: Resolution = .hd1080
    private(set) var wifiAddress: String?
    private(set) var cameraDenied = false
    private(set) var cameraError: String?

    @ObservationIgnored let camera = CameraCapture()
    @ObservationIgnored private var encoder: H264Encoder?
    @ObservationIgnored private var server: StreamServer?
    @ObservationIgnored private let advertiser = BonjourAdvertiser()

    // MARK: - Ciclo de vida

    func onAppear() {
        refreshAddress()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.startCamera() } else { self.cameraDenied = true }
                }
            }
        default:
            cameraDenied = true
        }
    }

    func becameActive() {
        refreshAddress()
        // Al volver de segundo plano el listener puede haber muerto: reiniciarlo.
        if isStreaming, case .error = status {
            stopStreaming()
            startStreaming()
        }
    }

    func setResolution(_ newValue: Resolution) {
        guard !isStreaming, newValue != resolution else { return }
        resolution = newValue
        startCamera()
    }

    // MARK: - Transmisión

    func toggleStreaming() {
        isStreaming ? stopStreaming() : startStreaming()
    }

    func startStreaming() {
        guard !isStreaming, !cameraDenied else { return }
        let resolution = resolution
        let server = StreamServer(port: Self.port)
        do {
            let encoder = try H264Encoder(config: .init(width: resolution.width,
                                                        height: resolution.height,
                                                        fps: CameraCapture.fps,
                                                        bitrate: resolution.bitrate)) { [weak server] data, isKeyframe in
                server?.send(data, isKeyframe: isKeyframe)
            }
            server.onClientConnected = { [weak encoder] in
                encoder?.requestKeyframe()
            }
            server.onEvent = { [weak self] event in
                DispatchQueue.main.async { self?.handle(event) }
            }
            try server.start()
            advertiser.start(port: Self.port)

            // Solo se codifica cuando hay alguien mirando (ahorra batería y temperatura).
            camera.setSampleHandler { [weak encoder, weak server] sampleBuffer in
                guard let server, server.hasClient else { return }
                encoder?.encode(sampleBuffer)
            }

            self.server = server
            self.encoder = encoder
            isStreaming = true
            status = .starting
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            server.stop()
            status = .error(error.localizedDescription)
        }
    }

    func stopStreaming() {
        guard isStreaming else { return }
        isStreaming = false
        status = .idle
        UIApplication.shared.isIdleTimerDisabled = false

        let encoder = self.encoder
        advertiser.stop()
        server?.stop()
        server = nil
        self.encoder = nil
        camera.setSampleHandler(nil) {
            encoder?.invalidate()
        }
    }

    // MARK: - Privado

    private func startCamera() {
        cameraError = nil
        camera.start(resolution: resolution) { [weak self] error in
            self?.cameraError = error?.localizedDescription
        }
    }

    private func refreshAddress() {
        wifiAddress = NetworkInfo.wifiIPv4()
    }

    private func handle(_ event: StreamServer.Event) {
        guard isStreaming else { return }
        switch event {
        case .listening:
            status = .waiting
        case .clientConnected(let peer):
            status = .connected(peer)
        case .clientDisconnected:
            status = .waiting
        case .failed(let message):
            status = .error(message)
        }
        refreshAddress()
    }
}
