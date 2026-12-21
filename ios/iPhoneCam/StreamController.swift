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
    static let controlPort: UInt16 = 5001

    private(set) var status: Status = .idle
    private(set) var isStreaming = false
    /// La que eligió el usuario; ver `activeResolution`.
    private(set) var resolution: Resolution = .hd1080
    private(set) var isReducedByHeat = false
    private(set) var settings = CameraSettings()
    private(set) var capabilities = CameraCapabilities()
    private(set) var wifiAddress: String?
    private(set) var cameraDenied = false
    private(set) var cameraError: String?

    var activeResolution: Resolution { isReducedByHeat ? .hd720 : resolution }

    @ObservationIgnored let camera = CameraCapture()
    @ObservationIgnored private let currentEncoder = Locked<H264Encoder?>(nil)
    @ObservationIgnored private var server: StreamServer?
    @ObservationIgnored private var controlServer: ControlServer?
    @ObservationIgnored private let advertiser = BonjourAdvertiser()
    @ObservationIgnored private var thermalObserver: NSObjectProtocol?
    /// Lente que está capturando de verdad, para volver a ella si la nueva falla.
    @ObservationIgnored private var workingLens: Lens?

    // MARK: - Ciclo de vida

    func onAppear() {
        refreshAddress()
        observeTemperature()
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
        // iOS apaga la linterna en segundo plano.
        if workingLens != nil { camera.apply(settings) }
        guard isStreaming else { return }
        // Al volver de segundo plano los listeners pueden haber muerto: reiniciarlos.
        if case .error = status {
            stopStreaming()
            startStreaming()
        } else {
            startControlServer()
        }
    }

    // MARK: - Cámara

    func setResolution(_ newValue: Resolution) {
        guard newValue != resolution else { return }
        let previous = activeResolution
        resolution = newValue
        if activeResolution != previous { startCamera() }
        publishState()
    }

    func update(_ change: (inout CameraSettings) -> Void) {
        var updated = settings
        change(&updated)
        if updated.lens != settings.lens {
            guard capabilities.lenses.contains(updated.lens) else { return }
            // Zoom, bloqueo y exposición son de cada lente: empezar de cero.
            var fresh = CameraSettings(lens: updated.lens, torch: settings.torch)
            change(&fresh)
            settings = fresh
            startCamera()
        } else {
            settings = updated.clamped(to: capabilities)
            camera.apply(settings)
        }
        publishState()
    }

    func focus(atPreviewPoint point: CGPoint) {
        if settings.locked { update { $0.locked = false } }
        camera.focus(atPreviewPoint: point)
    }

    // MARK: - Transmisión

    func toggleStreaming() {
        isStreaming ? stopStreaming() : startStreaming()
    }

    func startStreaming() {
        guard !isStreaming, !cameraDenied else { return }
        let server = StreamServer(port: Self.port)
        do {
            server.onClientConnected = { [currentEncoder] in
                currentEncoder.get()?.requestKeyframe()
            }
            server.onEvent = { [weak self] event in
                DispatchQueue.main.async { self?.handle(event) }
            }
            try installEncoder(for: server)
            try server.start()
            advertiser.start(port: Self.port)

            self.server = server
            isStreaming = true
            status = .starting
            UIApplication.shared.isIdleTimerDisabled = true
            startControlServer()
        } catch {
            server.stop()
            removeEncoder()
            status = .error(error.localizedDescription)
        }
    }

    func stopStreaming() {
        guard isStreaming else { return }
        isStreaming = false
        status = .idle
        UIApplication.shared.isIdleTimerDisabled = false

        advertiser.stop()
        controlServer?.stop()
        controlServer = nil
        server?.stop()
        server = nil
        removeEncoder()
    }

    // MARK: - Codificador

    /// Crea el codificador para `activeResolution` y retira el anterior.
    private func installEncoder(for server: StreamServer) throws {
        let resolution = activeResolution
        let encoder = try H264Encoder(config: .init(width: resolution.width,
                                                    height: resolution.height,
                                                    fps: CameraCapture.fps,
                                                    bitrate: resolution.bitrate)) { [weak server] data, isKeyframe in
            server?.send(data, isKeyframe: isKeyframe)
        }
        let old = currentEncoder.get()
        currentEncoder.set(encoder)
        // Solo se codifica cuando hay alguien mirando (ahorra batería y temperatura).
        camera.setSampleHandler { [weak encoder, weak server] sampleBuffer in
            guard let server, server.hasClient else { return }
            encoder?.encode(sampleBuffer)
        } completion: {
            old?.invalidate()
        }
    }

    private func removeEncoder() {
        let old = currentEncoder.get()
        currentEncoder.set(nil)
        camera.setSampleHandler(nil) { old?.invalidate() }
    }

    // MARK: - Control desde la PC

    private func startControlServer() {
        controlServer?.stop()
        let control = ControlServer(port: Self.controlPort)
        control.onCommand = { [weak self] command in
            DispatchQueue.main.async { self?.handle(command) }
        }
        do {
            try control.start()
            controlServer = control
            publishState()
        } catch {
            NSLog("Control: %@", error.localizedDescription)
            controlServer = nil
        }
    }

    private func handle(_ command: ControlCommand) {
        if let resolution = command.resolution { setResolution(resolution) }
        update { settings in
            if let lens = command.lens { settings.lens = lens }
            if let zoom = command.zoom { settings.zoom = zoom }
            if let torch = command.torch { settings.torch = torch }
            if let locked = command.locked { settings.locked = locked }
            if let exposure = command.exposure { settings.exposure = exposure }
        }
    }

    private func publishState() {
        controlServer?.publish(ControlState(
            lens: settings.lens,
            lenses: capabilities.lenses,
            zoom: settings.zoom,
            maxZoom: capabilities.maxZoom,
            torch: settings.torch,
            hasTorch: capabilities.hasTorch,
            locked: settings.locked,
            exposure: settings.exposure,
            minExposure: capabilities.exposureRange.lowerBound,
            maxExposure: capabilities.exposureRange.upperBound,
            resolution: resolution,
            activeResolution: activeResolution
        ))
    }

    // MARK: - Privado

    private func startCamera() {
        let lens = settings.lens
        camera.start(resolution: activeResolution, lens: lens) { [weak self] result in
            // Si entretanto se eligió otra lente, ya viene otro resultado en camino.
            guard let self, lens == self.settings.lens else { return }
            switch result {
            case .success(let capabilities):
                self.cameraError = nil
                self.workingLens = lens
                self.capabilities = capabilities
                self.settings = self.settings.clamped(to: capabilities)
                self.camera.apply(self.settings)
                self.updateEncoderResolution()
            case .failure(let error):
                self.cameraError = error.localizedDescription
                if let workingLens = self.workingLens {
                    self.settings = CameraSettings(lens: workingLens)
                    self.camera.apply(self.settings)
                }
            }
            self.publishState()
        }
    }

    private func updateEncoderResolution() {
        guard isStreaming, let server, currentEncoder.get()?.config.width != activeResolution.width else { return }
        do {
            try installEncoder(for: server)
        } catch {
            stopStreaming()
            status = .error(error.localizedDescription)
        }
    }

    private func observeTemperature() {
        guard thermalObserver == nil else { return }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.temperatureChanged()
        }
        temperatureChanged()
    }

    private func temperatureChanged() {
        let reduce = ThermalPolicy.shouldReduce(ProcessInfo.processInfo.thermalState, currentlyReduced: isReducedByHeat)
        guard reduce != isReducedByHeat else { return }
        let previous = activeResolution
        isReducedByHeat = reduce
        if activeResolution != previous, workingLens != nil { startCamera() }
        publishState()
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
