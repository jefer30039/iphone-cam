import Foundation

/// Utilidades para el formato H.264 Annex B (NAL units separadas por start codes 00 00 00 01),
/// que es lo que el receptor (ffmpeg `-f h264`) espera por el socket.
enum AnnexB {
    static let startCode: [UInt8] = [0, 0, 0, 1]

    /// Convierte NAL units en formato AVCC (cada una precedida por su longitud en
    /// `nalLengthSize` bytes big-endian, como las entrega VideoToolbox) a Annex B.
    /// Devuelve `nil` si los datos están truncados o mal formados.
    static func fromAVCC(_ avcc: Data, nalLengthSize: Int = 4) -> Data? {
        guard (1...4).contains(nalLengthSize) else { return nil }
        var out = Data(capacity: avcc.count + 4 * 8)
        var index = avcc.startIndex
        while index < avcc.endIndex {
            guard avcc.endIndex - index >= nalLengthSize else { return nil }
            var length = 0
            for offset in 0..<nalLengthSize {
                length = (length << 8) | Int(avcc[index + offset])
            }
            index += nalLengthSize
            guard avcc.endIndex - index >= length else { return nil }
            if length > 0 {
                out.append(contentsOf: startCode)
                out.append(avcc[index..<(index + length)])
            }
            index += length
        }
        return out
    }

    /// SPS/PPS (sin start code) → bloque Annex B listo para anteponer a un keyframe.
    static func parameterSets(_ sets: [Data]) -> Data {
        var out = Data()
        for set in sets {
            out.append(contentsOf: startCode)
            out.append(set)
        }
        return out
    }

    /// Tipos de NAL (5 = IDR, 7 = SPS, 8 = PPS, 1 = slice no-IDR…) presentes en un buffer Annex B.
    static func nalTypes(in data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var types: [UInt8] = []
        var i = 0
        while i + 3 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                types.append(bytes[i + 3] & 0x1F)
                i += 3
            } else {
                i += 1
            }
        }
        return types
    }
}
