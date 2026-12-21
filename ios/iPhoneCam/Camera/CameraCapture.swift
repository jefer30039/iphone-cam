import AVFoundation
import UIKit

enum Resolution: String, CaseIterable, Codable, Identifiable {
    case hd720 = "720p"
    case hd1080 = "1080p"

    var id: String { rawValue }

    var preset: AVCaptureSession.Preset {
        switch self {
        case .hd720: return .hd1280x720
        case .hd1080: return .hd1920x1080
        }
    }

    var width: Int32 { self == .hd720 ? 1280 : 1920 }
    var height: Int32 { self == .hd720 ? 720 : 1080 }

    /// Bits por segundo.
    var bitrate: Int { self == .hd720 ? 4_000_000 : 7_000_000 }
}

/// Captura de video con AVFoundation. Entrega frames NV12 en horizontal (16:9) por
/// `setSampleHandler`. La imagen se mantiene derecha sin importar hacia qué lado
/// gires el teléfono en horizontal (0° o 180°). En vertical se conserva el último
/// ángulo horizontal, porque el receptor espera un tamaño fijo.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum CameraError: LocalizedError {
        case noCamera
        case cannotAddInput
        case cannotAddOutput

        var errorDescription: String? {
            switch self {
            case .noCamera: return "No se encontró la cámara."
            case .cannotAddInput: return "No se pudo abrir la cámara."
            case .cannotAddOutput: return "No se pudo configurar la salida de video."
            }
        }
    }

    static let fps: Int32 = 30
    /// Más allá de esto el zoom digital ya no sirve para una videollamada.
    private static let zoomLimit = 8.0
    private static let exposureLimit = 3.0

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "iphonecam.camera.session")
    private let videoQueue = DispatchQueue(label: "iphonecam.camera.video", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    /// Solo se toca en `sessionQueue`.
    private var input: AVCaptureDeviceInput?

    /// Solo se toca en `videoQueue`.
    private var sampleHandler: ((CMSampleBuffer) -> Void)?

    // Solo en el hilo principal.
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var currentDevice: AVCaptureDevice?
    /// Último ángulo horizontal (0° o 180°) aplicado a la salida.
    private var captureAngle: CGFloat = 0
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []

    // MARK: - API

    /// Configura (o reconfigura) la sesión y la arranca. `completion` en el hilo principal.
    /// Si la lente nueva falla, sigue la anterior.
    func start(resolution: Resolution, lens: Lens, completion: @escaping (Result<CameraCapabilities, Error>) -> Void) {
        sessionQueue.async {
            do {
                let device = try self.configure(resolution, lens: lens)
                self.lockFrameRate(Self.fps)
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                let capabilities = Self.capabilities(of: device)
                DispatchQueue.main.async {
                    self.deviceDidChange(to: device)
                    completion(.success(capabilities))
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Aplica zoom, linterna, bloqueo y exposición a la lente activa.
    func apply(_ settings: CameraSettings) {
        sessionQueue.async {
            self.withLockedDevice { device in
                let zoom = min(max(CGFloat(settings.zoom), device.minAvailableVideoZoomFactor),
                               device.maxAvailableVideoZoomFactor)
                if device.videoZoomFactor != zoom {
                    device.videoZoomFactor = zoom
                }

                let torch: AVCaptureDevice.TorchMode = settings.torch ? .on : .off
                if device.hasTorch, device.torchMode != torch, device.isTorchModeSupported(torch),
                   torch == .off || device.isTorchAvailable {
                    device.torchMode = torch
                }

                let bias = min(max(Float(settings.exposure), device.minExposureTargetBias), device.maxExposureTargetBias)
                if device.exposureTargetBias != bias {
                    device.setExposureTargetBias(bias, completionHandler: nil)
                }

                if settings.locked {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                } else if device.focusMode == .locked || device.exposureMode == .locked {
                    Self.setContinuousFocusAndExposure(device, at: CGPoint(x: 0.5, y: 0.5))
                }
            }
        }
    }

    /// Enfoca y mide la luz en un punto de la vista previa. Hilo principal.
    func focus(atPreviewPoint point: CGPoint) {
        guard let devicePoint = previewLayer?.captureDevicePointConverted(fromLayerPoint: point),
              (0...1).contains(devicePoint.x), (0...1).contains(devicePoint.y) else { return }
        sessionQueue.async {
            self.withLockedDevice { Self.setContinuousFocusAndExposure($0, at: devicePoint) }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    /// Cambia quién recibe los frames. `completion` corre en la cola de video, después
    /// del cambio: a partir de ahí el handler anterior ya no se vuelve a llamar.
    func setSampleHandler(_ handler: ((CMSampleBuffer) -> Void)?, completion: (() -> Void)? = nil) {
        videoQueue.async {
            self.sampleHandler = handler
            completion?()
        }
    }

    /// Llamar desde el hilo principal cuando la vista previa tenga su capa.
    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        setupRotation()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        sampleHandler?(sampleBuffer)
    }

    // MARK: - Configuración (en sessionQueue)

    private func configure(_ resolution: Resolution, lens: Lens) throws -> AVCaptureDevice {
        guard let device = lens.device else { throw CameraError.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if input?.device != device {
            let newInput = try AVCaptureDeviceInput(device: device)
            let oldInput = input
            if let oldInput { session.removeInput(oldInput) }
            guard session.canAddInput(newInput) else {
                if let oldInput { session.addInput(oldInput) }
                throw CameraError.cannotAddInput
            }
            session.addInput(newInput)
            input = newInput
        }

        if session.canSetSessionPreset(resolution.preset) {
            session.sessionPreset = resolution.preset
        }

        if !session.outputs.contains(output) {
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            guard session.canAddOutput(output) else { throw CameraError.cannotAddOutput }
            session.addOutput(output)
        }
        return device
    }

    private static func capabilities(of device: AVCaptureDevice) -> CameraCapabilities {
        CameraCapabilities(
            lenses: Lens.available,
            maxZoom: min(Double(device.maxAvailableVideoZoomFactor), zoomLimit),
            hasTorch: device.hasTorch,
            exposureRange: max(Double(device.minExposureTargetBias), -exposureLimit)...min(Double(device.maxExposureTargetBias), exposureLimit)
        )
    }

    private func withLockedDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let device = input?.device, (try? device.lockForConfiguration()) != nil else { return }
        body(device)
        device.unlockForConfiguration()
    }

    /// El dispositivo debe estar bloqueado para configuración.
    private static func setContinuousFocusAndExposure(_ device: AVCaptureDevice, at point: CGPoint) {
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
    }

    private func lockFrameRate(_ fps: Int32) {
        guard let device = input?.device else { return }
        let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
        }
        guard supported, (try? device.lockForConfiguration()) != nil else { return }
        let duration = CMTime(value: 1, timescale: fps)
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    // MARK: - Rotación (hilo principal)

    private func deviceDidChange(to device: AVCaptureDevice) {
        if let currentDevice, currentDevice.position != device.position {
            // El sensor frontal está montado al revés que los traseros.
            captureAngle = 180 - captureAngle
        }
        if currentDevice != device {
            currentDevice = device
            rotationObservations = []
            rotationCoordinator = nil
        }
        // Al cambiar de entrada la salida estrena conexión, sin el ángulo anterior.
        applyCaptureAngle()
        setupRotation()
    }

    private func setupRotation() {
        guard rotationCoordinator == nil, let device = currentDevice, let previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        rotationObservations = [
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let self, coordinator === self.rotationCoordinator,
                          let connection = self.previewLayer?.connection,
                          connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            },
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                DispatchQueue.main.async {
                    guard let self, coordinator === self.rotationCoordinator else { return }
                    self.updateCaptureAngle(angle)
                }
            },
        ]
    }

    /// Solo acepta 0° o 180° para que la salida siempre sea horizontal y del mismo tamaño.
    private func updateCaptureAngle(_ angle: CGFloat) {
        var normalized = angle.truncatingRemainder(dividingBy: 360)
        if normalized < 0 { normalized += 360 }
        guard normalized == 0 || normalized == 180 else { return }
        captureAngle = normalized
        applyCaptureAngle()
    }

    private func applyCaptureAngle() {
        let angle = captureAngle
        sessionQueue.async {
            guard let connection = self.output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(angle),
                  connection.videoRotationAngle != angle
            else { return }
            connection.videoRotationAngle = angle
        }
    }
}
