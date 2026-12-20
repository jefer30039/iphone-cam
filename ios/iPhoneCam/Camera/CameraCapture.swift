import AVFoundation
import UIKit

enum Resolution: String, CaseIterable, Identifiable {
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

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "iphonecam.camera.session")
    private let videoQueue = DispatchQueue(label: "iphonecam.camera.video", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?

    /// Solo se toca en `videoQueue`.
    private var sampleHandler: ((CMSampleBuffer) -> Void)?

    // Solo en el hilo principal.
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []

    // MARK: - API

    /// Configura (o reconfigura) la sesión y la arranca. `completion` en el hilo principal.
    func start(resolution: Resolution, completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            do {
                try self.configure(resolution)
                self.lockFrameRate(Self.fps)
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                DispatchQueue.main.async {
                    self.setupRotationIfPossible()
                    completion(nil)
                }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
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
        setupRotationIfPossible()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        sampleHandler?(sampleBuffer)
    }

    // MARK: - Configuración (en sessionQueue)

    private func configure(_ resolution: Resolution) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if input == nil {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                throw CameraError.noCamera
            }
            let newInput = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(newInput) else { throw CameraError.cannotAddInput }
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

    private func setupRotationIfPossible() {
        guard rotationCoordinator == nil, let device = input?.device, let previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        rotationObservations = [
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = self?.previewLayer?.connection,
                          connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            },
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
                self?.updateCaptureAngle(coordinator.videoRotationAngleForHorizonLevelCapture)
            },
        ]
    }

    /// Solo acepta 0° o 180° para que la salida siempre sea horizontal y del mismo tamaño.
    private func updateCaptureAngle(_ angle: CGFloat) {
        var normalized = angle.truncatingRemainder(dividingBy: 360)
        if normalized < 0 { normalized += 360 }
        guard normalized == 0 || normalized == 180 else { return }
        sessionQueue.async {
            guard let connection = self.output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(normalized),
                  connection.videoRotationAngle != normalized
            else { return }
            connection.videoRotationAngle = normalized
        }
    }
}
