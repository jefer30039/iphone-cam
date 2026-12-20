import CoreMedia
import CoreVideo
import XCTest
@testable import iPhoneCam

final class H264EncoderTests: XCTestCase {
    private let width = 320
    private let height = 240

    private func makeEncoder(_ frames: Locked<[(Data, Bool)]>) throws -> H264Encoder {
        do {
            return try H264Encoder(config: .init(width: Int32(width), height: Int32(height), fps: 30, bitrate: 500_000)) { data, isKey in
                frames.withLock { $0.append((data, isKey)) }
            }
        } catch {
            throw XCTSkip("VideoToolbox H.264 no disponible en este entorno: \(error)")
        }
    }

    private func makePixelBuffer(luma: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
        let pixelBuffer = buffer!
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane)!
            let size = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane) * CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            memset(base, plane == 0 ? Int32(luma) : 128, size)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }

    private func encodeFrames(_ encoder: H264Encoder, range: Range<Int>) {
        for i in range {
            encoder.encode(pixelBuffer: makePixelBuffer(luma: UInt8((i * 23) % 200 + 16)),
                           pts: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        encoder.flush()
    }

    func testFirstFrameIsKeyframeWithSPSAndPPS() throws {
        let frames = Locked<[(Data, Bool)]>([])
        let encoder = try makeEncoder(frames)
        encodeFrames(encoder, range: 0..<10)

        let output = frames.get()
        XCTAssertFalse(output.isEmpty, "el codificador no produjo frames")
        guard let first = output.first else { return }

        XCTAssertTrue(first.1, "el primer frame debe ser keyframe")
        let types = AnnexB.nalTypes(in: first.0)
        XCTAssertTrue(types.contains(7), "falta SPS: \(types)")
        XCTAssertTrue(types.contains(8), "falta PPS: \(types)")
        XCTAssertTrue(types.contains(5), "falta IDR: \(types)")
        if let sps = types.firstIndex(of: 7), let idr = types.firstIndex(of: 5) {
            XCTAssertLessThan(sps, idr, "SPS debe ir antes del IDR")
        }
        XCTAssertEqual(Array(first.0.prefix(4)), AnnexB.startCode)

        for frame in output.dropFirst() where !frame.1 {
            XCTAssertFalse(AnnexB.nalTypes(in: frame.0).contains(7), "frames no-keyframe no llevan SPS")
        }
    }

    func testRequestKeyframeForcesIDR() throws {
        let frames = Locked<[(Data, Bool)]>([])
        let encoder = try makeEncoder(frames)
        encodeFrames(encoder, range: 0..<5)
        let before = frames.get().count

        encoder.requestKeyframe()
        encodeFrames(encoder, range: 5..<6)

        let output = frames.get()
        XCTAssertGreaterThan(output.count, before)
        guard let last = output.last else { return }
        XCTAssertTrue(last.1, "tras requestKeyframe() el siguiente frame debe ser keyframe")
        XCTAssertTrue(AnnexB.nalTypes(in: last.0).contains(7))
    }
}
