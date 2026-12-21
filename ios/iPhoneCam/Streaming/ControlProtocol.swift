import Foundation

/// Canal de control: un objeto JSON por línea en cada sentido.
/// PC → iPhone: solo los campos que se quieren cambiar.
struct ControlCommand: Codable, Equatable {
    var lens: Lens?
    var zoom: Double?
    var torch: Bool?
    var locked: Bool?
    var exposure: Double?
    var resolution: Resolution?
}

/// iPhone → PC: el estado completo, al conectarse y después de cada cambio.
struct ControlState: Codable, Equatable {
    var lens: Lens
    var lenses: [Lens]
    var zoom: Double
    var maxZoom: Double
    var torch: Bool
    var hasTorch: Bool
    var locked: Bool
    var exposure: Double
    var minExposure: Double
    var maxExposure: Double
    var resolution: Resolution
    /// Difiere de `resolution` cuando se bajó por temperatura.
    var activeResolution: Resolution
}

/// Junta los pedazos que llegan por TCP y devuelve las líneas completas.
struct LineBuffer {
    static let maxLength = 16_384
    private var pending = Data()

    /// `nil` si el otro lado manda una línea absurdamente larga.
    mutating func append(_ data: Data) -> [Data]? {
        pending.append(data)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = Data(pending[pending.startIndex..<newline])
            pending = Data(pending[pending.index(after: newline)...])
            if !line.isEmpty { lines.append(line) }
        }
        return pending.count > Self.maxLength ? nil : lines
    }
}
