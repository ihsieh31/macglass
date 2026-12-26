import CoreMedia
import CoreVideo
import Foundation
import MacGlassCore
import VideoToolbox

/// Hardware encoder tuned for the lowest delay: no reordering, no look-ahead.
final class VideoEncoder {
    enum Codec: UInt8 {
        case h264 = 0, hevc = 1
        var type: CMVideoCodecType { self == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264 }
    }

    struct Output {
        var data: Data
        var isKey: Bool
        /// Present on key frames: codec name and configuration record for the decoder.
        var setup: (codec: String, record: Data)?
    }

    let codec: Codec
    let width: Int
    let height: Int
    private var session: VTCompressionSession?
    private var appliedBitrate = 0.0
    private var count: Int64 = 0

    init?(codec: Codec, width: Int, height: Int, bitrate: Double) {
        self.codec = codec
        self.width = width
        self.height = height
        let spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
                                     kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: codec.type, encoderSpecification: spec as CFDictionary,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let session else { return nil }
        func set(_ key: CFString, _ value: CFTypeRef) {
            let status = VTSessionSetProperty(session, key: key, value: value)
            if status != noErr { Log.info("encoder property \(key) rejected: \(status)") }
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel, codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        // Key frames are only made on request; they are large and would cause a visible hitch.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000 as CFNumber)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_sRGB)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    func setBitrate(_ value: Double) {
        guard let session, abs(value - appliedBitrate) > appliedBitrate * 0.03 else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: value as CFNumber)
        appliedBitrate = value
    }

    func encode(_ buffer: CVPixelBuffer, forceKey: Bool, completion: @escaping (Output?) -> Void) {
        guard let session else { return completion(nil) }
        count += 1
        let time = CMTime(value: count, timescale: 60)
        let options = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [codec] status, _, sample in
            guard status == noErr, let sample, let block = sample.dataBuffer else { return completion(nil) }
            var data = Data(count: block.dataLength)
            let copied = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength, destination: $0.baseAddress!) }
            guard copied == noErr else { return completion(nil) }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let isKey = !((attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
            completion(Output(data: data, isKey: isKey, setup: isKey ? Self.setup(sample.formatDescription, codec) : nil))
        }
        if status != noErr { completion(nil) }
    }

    private static func setup(_ format: CMFormatDescription?, _ codec: Codec) -> (String, Data)? {
        guard let format, let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] else { return nil }
        let key = codec == .hevc ? "hvcC" : "avcC"
        guard let record = (atoms[key] as? Data) ?? (atoms[key] as? [Data])?.first,
              let name = codec == .hevc ? CodecString.hevc(hvcC: record) : CodecString.h264(avcC: record) else { return nil }
        return (name, record)
    }
}
