import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

public struct EncodedVideoFrame: Sendable {
    public let data: Data
    public let ptsUs: UInt64
    public let isKeyframe: Bool
    public let hasConfig: Bool

    public init(data: Data, ptsUs: UInt64, isKeyframe: Bool, hasConfig: Bool) {
        self.data = data
        self.ptsUs = ptsUs
        self.isKeyframe = isKeyframe
        self.hasConfig = hasConfig
    }
}

public enum H264EncoderError: Error {
    case sessionCreationFailed(OSStatus)
    case encodingFailed(OSStatus)
}

/// Low-latency hardware H.264 encoder backed by `VTCompressionSession`.
/// Outputs Annex-B byte streams with SPS/PPS prepended before every keyframe.
public final class H264HardwareEncoder: @unchecked Sendable {
    public typealias FrameHandler = @Sendable (EncodedVideoFrame) -> Void

    private let queue = DispatchQueue(label: "dev.trihieuvo.icam.encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var currentWidth: Int32 = 1920
    private var currentHeight: Int32 = 1080
    private var currentFps: Int32 = 30
    private var currentBitrateBps: Int = 6_000_000
    private var forceNextKeyframe = true
    private var keyframeIntervalSeconds: Double = 1.5

    public var onEncodedFrame: FrameHandler?
    public var onError: (@Sendable (Error) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func configure(width: Int32, height: Int32, fps: Int32, bitrateBps: Int) {
        queue.sync {
            let needsRebuild = session == nil
                || currentWidth != width
                || currentHeight != height
                || currentFps != fps

            currentWidth = width
            currentHeight = height
            currentFps = max(1, fps)
            currentBitrateBps = max(500_000, bitrateBps)

            if needsRebuild {
                invalidateLocked()
                do {
                    try createSessionLocked()
                } catch {
                    onError?(error)
                }
            } else {
                applyRateControlLocked()
                forceNextKeyframe = true
            }
        }
    }

    public func updateBitrate(_ bitrateBps: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.currentBitrateBps = max(500_000, bitrateBps)
            self.applyRateControlLocked()
        }
    }

    public func requestKeyframe() {
        queue.async { [weak self] in
            self?.forceNextKeyframe = true
        }
    }

    public func encode(sampleBuffer: CMSampleBuffer, ptsUs: UInt64) {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        encode(pixelBuffer: imageBuffer, ptsUs: ptsUs, duration: duration)
    }

    public func encode(pixelBuffer: CVPixelBuffer, ptsUs: UInt64, duration: CMTime = .invalid) {
        let width = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let height = Int32(CVPixelBufferGetHeight(pixelBuffer))

        queue.async { [weak self] in
            guard let self else { return }

            if self.session == nil || self.currentWidth != width || self.currentHeight != height {
                self.currentWidth = width
                self.currentHeight = height
                self.invalidateLocked()
                do {
                    try self.createSessionLocked()
                } catch {
                    self.onError?(error)
                    return
                }
            }

            guard let session = self.session else { return }

            let pts = CMTime(value: Int64(ptsUs), timescale: 1_000_000)
            let frameDuration: CMTime
            if duration.isValid && duration.isNumeric && duration.seconds > 0 {
                frameDuration = duration
            } else {
                frameDuration = CMTime(value: 1, timescale: self.currentFps)
            }

            var frameProperties: CFDictionary?
            if self.forceNextKeyframe {
                self.forceNextKeyframe = false
                frameProperties = [
                    kVTEncodeFrameOptionKey_ForceKeyFrame: true,
                ] as CFDictionary
            }

            var infoFlags = VTEncodeInfoFlags()
            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: frameDuration,
                frameProperties: frameProperties,
                sourceFrameRefcon: nil,
                infoFlagsOut: &infoFlags
            )

            if status != noErr {
                self.onError?(H264EncoderError.encodingFailed(status))
            }
        }
    }

    public func stop() {
        queue.sync {
            invalidateLocked()
        }
    }

    private func createSessionLocked() throws {
        var newSession: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { refcon, _, status, infoFlags, sampleBuffer in
            guard let refcon else { return }
            let encoder = Unmanaged<H264HardwareEncoder>.fromOpaque(refcon).takeUnretainedValue()
            encoder.handleEncodedSample(status: status, infoFlags: infoFlags, sampleBuffer: sampleBuffer)
        }

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: currentWidth,
            height: currentHeight,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &newSession
        )

        guard status == noErr, let created = newSession else {
            throw H264EncoderError.sessionCreationFailed(status)
        }

        let maxKeyframeInterval = max(Int(currentFps), Int((Double(currentFps) * keyframeIntervalSeconds).rounded()))

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: currentFps))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: maxKeyframeInterval))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: keyframeIntervalSeconds))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))

        session = created
        applyRateControlLocked()
        forceNextKeyframe = true
        VTCompressionSessionPrepareToEncodeFrames(created)
    }

    private func applyRateControlLocked() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: currentBitrateBps))

        let maxBytesPerSecond = max(125_000, Int(Double(currentBitrateBps) / 8.0 * 1.5))
        let dataRateLimits = [NSNumber(value: maxBytesPerSecond), NSNumber(value: 1)] as CFArray
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits)
    }

    private func invalidateLocked() {
        guard let existing = session else { return }
        session = nil
        VTCompressionSessionCompleteFrames(existing, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(existing)
    }

    private func handleEncodedSample(
        status: OSStatus,
        infoFlags: VTEncodeInfoFlags,
        sampleBuffer: CMSampleBuffer?
    ) {
        guard status == noErr,
              !infoFlags.contains(.frameDropped),
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return
        }

        let isKeyframe = Self.isSyncSample(sampleBuffer)
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUs: UInt64
        if pts.isValid && pts.isNumeric {
            let scaled = CMTimeConvertScale(pts, timescale: 1_000_000, method: .roundHalfAwayFromZero)
            ptsUs = scaled.value >= 0 ? UInt64(scaled.value) : 0
        } else {
            ptsUs = 0
        }

        var nalLengthHeaderSize: Int32 = 4
        var parameterSets: [Data] = []
        var parameterSetCount = 0

        let countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalLengthHeaderSize
        )

        if isKeyframe && countStatus == noErr && parameterSetCount > 0 {
            for index in 0..<parameterSetCount {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let paramStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDescription,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if paramStatus == noErr, let pointer, size > 0 {
                    parameterSets.append(Data(bytes: pointer, count: size))
                }
            }
        }

        let totalLength = CMBlockBufferGetDataLength(dataBuffer)
        guard totalLength > 0 else { return }

        var avccData = Data(count: totalLength)
        let copyStatus = avccData.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let destination = rawBuffer.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferCopyDataBytes(
                dataBuffer,
                atOffset: 0,
                dataLength: totalLength,
                destination: destination
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        do {
            let hasConfig = isKeyframe && !parameterSets.isEmpty
            let annexBData = try AnnexBFormatter.format(
                avccData: avccData,
                lengthHeaderSize: Int(nalLengthHeaderSize),
                parameterSets: parameterSets,
                prependParameterSets: hasConfig
            )
            let frame = EncodedVideoFrame(
                data: annexBData,
                ptsUs: ptsUs,
                isKeyframe: isKeyframe,
                hasConfig: hasConfig
            )
            onEncodedFrame?(frame)
        } catch {
            onError?(error)
        }
    }

    private static func isSyncSample(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        return !notSync
    }
}
