import CoreMedia
import Foundation
import VideoToolbox

/// Codificador H.264 por hardware (VideoToolbox) configurado para baja latencia:
/// tiempo real, sin B-frames, keyframe cada ~1 s. Entrega cada frame ya en Annex B,
/// con SPS/PPS delante de cada keyframe.
final class H264Encoder {
    struct Config: Equatable {
        var width: Int32
        var height: Int32
        var fps: Int32 = 30
        /// Bits por segundo.
        var bitrate: Int
    }

    enum EncoderError: LocalizedError {
        case createFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .createFailed(let status): return "No se pudo crear el codificador H.264 (\(status))."
            }
        }
    }

    let config: Config

    private var session: VTCompressionSession?
    private let forceKeyframe = Locked(true)
    /// Se llama en un hilo interno de VideoToolbox: (frame Annex B, ¿es keyframe?).
    private let onFrame: (Data, Bool) -> Void

    init(config: Config, onFrame: @escaping (Data, Bool) -> Void) throws {
        self.config = config
        self.onFrame = onFrame

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: config.width,
            height: config.height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw EncoderError.createFailed(status) }
        session = created

        setProperty(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        setProperty(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        setProperty(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        setProperty(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: config.fps))
        setProperty(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 1.0))
        setProperty(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: config.fps))
        setProperty(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: config.bitrate))
        // Tope duro: 1,5× el promedio, medido en bytes por segundo.
        let bytesPerSecond = config.bitrate * 3 / 2 / 8
        setProperty(kVTCompressionPropertyKey_DataRateLimits,
                    [NSNumber(value: bytesPerSecond), NSNumber(value: 1)] as CFArray)
        setProperty(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)

        VTCompressionSessionPrepareToEncodeFrames(created)
    }

    deinit {
        invalidate()
    }

    /// El próximo frame saldrá como keyframe (p. ej. cuando se conecta un cliente nuevo).
    func requestKeyframe() {
        forceKeyframe.set(true)
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        encode(pixelBuffer: pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func encode(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let session else { return }
        let force = forceKeyframe.withLock { value -> Bool in
            let old = value
            value = false
            return old
        }
        let properties: CFDictionary? = force
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            : nil

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handleEncoded(sampleBuffer)
        }
    }

    /// Espera a que salgan todos los frames pendientes.
    func flush() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    func invalidate() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        self.session = nil
    }

    // MARK: - Privado

    private func setProperty(_ key: CFString, _ value: CFTypeRef) {
        guard let session else { return }
        let status = VTSessionSetProperty(session, key: key, value: value)
        if status != noErr {
            print("[H264Encoder] propiedad \(key) no aplicada: \(status)")
        }
    }

    private func handleEncoded(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let block = CMSampleBufferGetDataBuffer(sampleBuffer),
              let format = CMSampleBufferGetFormatDescription(sampleBuffer)
        else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyframe = !notSync

        var parameterSetCount = 0
        var nalLengthSize: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalLengthSize
        ) == noErr else { return }

        var output = Data()
        if isKeyframe {
            var sets: [Data] = []
            for index in 0..<parameterSetCount {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if status == noErr, let pointer {
                    sets.append(Data(bytes: pointer, count: size))
                }
            }
            output.append(AnnexB.parameterSets(sets))
        }

        let length = CMBlockBufferGetDataLength(block)
        var avcc = Data(count: length)
        let copyStatus = avcc.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr,
              let body = AnnexB.fromAVCC(avcc, nalLengthSize: Int(nalLengthSize))
        else { return }

        output.append(body)
        onFrame(output, isKeyframe)
    }
}
