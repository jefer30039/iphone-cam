import AVFoundation

enum Lens: String, CaseIterable, Codable, Identifiable {
    case ultraWide = "ultrawide"
    case wide
    case tele
    case front

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ultraWide: return "0,5×"
        case .wide: return "1×"
        case .tele: return "Tele"
        case .front: return "Frontal"
        }
    }

    var device: AVCaptureDevice? {
        switch self {
        case .ultraWide: return .default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide: return .default(.builtInWideAngleCamera, for: .video, position: .back)
        case .tele: return .default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: return .default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    static var available: [Lens] { allCases.filter { $0.device != nil } }
}

/// Lo que permite la lente activa.
struct CameraCapabilities: Equatable {
    var lenses: [Lens] = []
    var maxZoom: Double = 1
    var hasTorch = false
    var exposureRange: ClosedRange<Double> = 0...0
}

struct CameraSettings: Equatable {
    var lens: Lens = .wide
    /// Relativo a la lente activa: 1 = sin zoom digital.
    var zoom: Double = 1
    var torch = false
    /// Enfoque y exposición bloqueados.
    var locked = false
    /// Compensación de exposición en EV.
    var exposure: Double = 0

    func clamped(to capabilities: CameraCapabilities) -> CameraSettings {
        var result = self
        result.zoom = min(max(zoom, 1), capabilities.maxZoom)
        result.torch = torch && capabilities.hasTorch
        result.exposure = min(max(exposure, capabilities.exposureRange.lowerBound), capabilities.exposureRange.upperBound)
        return result
    }
}

enum ThermalPolicy {
    /// ¿Bajar a 720p? En `.fair` se mantiene lo que había, para no ir y venir entre resoluciones.
    static func shouldReduce(_ state: ProcessInfo.ThermalState, currentlyReduced: Bool) -> Bool {
        switch state {
        case .serious, .critical: return true
        case .nominal: return false
        default: return currentlyReduced
        }
    }
}
