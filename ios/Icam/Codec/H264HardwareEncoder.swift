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

public enum H264EncoderError: Error, LocalizedError, Equatable {
    case sessionCreationFailed(OSStatus)
    case encodingFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "Không thể tạo phiên mã hoá H.264 (OSStatus \(status))."
        case .encodingFailed(let status):
            return "Mã hoá khung hình H.264 thất bại (OSStatus \(status))."
        }
    }
}

/// Low-latency hardware H.264 encoder backed by `VTCompressionSession`.
/// Outputs Annex-B byte streams with SPS/PPS prepended before every keyframe.
public final class H264HardwareEncoder: @unchecked Sendable {
    public typealias FrameHandler = @Sendable (EncodedVideoFrame) -> Void

    private let queue = DispatchQueue(label: "dev.trihieuvo.icam.encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var isActive = false
    private var needsSessionReset = false
    private var currentWidth: Int32 = 1920
    private var currentHeight: Int32 = 1080
    private var currentFps: Int32 = 30
    private var currentBitrateBps: Int = 6_000_000
    private var forceNextKeyframe = true
    private var keyframeIntervalSeconds: Double = 1.5
    private var lastEncodedPtsUs: UInt64?
    private var lastErrorReportTime: CFAbsoluteTime = 0

    public var onEncodedFrame: FrameHandler?
    public var onError: (@Sendable (Error) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public static func nextMonotonicPtsUs(candidate: UInt64, last: UInt64?) -> UInt64 {
        guard let last else { return candidate }
        if candidate <= last {
            return last &+ 1
        }
        return candidate
    }

    public func configure(width: Int32, height: Int32, fps: Int32, bitrateBps: Int) {
        queue.sync {
            let needsRebuild = session == nil
                || needsSessionReset
                || currentWidth != width
                || currentHeight != height
                || currentFps != fps

            isActive = true
            currentWidth = max(16, width)
            currentHeight = max(16, height)
            currentFps = max(1, fps)
            currentBitrateBps = max(500_000, bitrateBps)

            if needsRebuild {
                invalidateLocked()
                do {
                    try createSessionLocked()
                } catch {
                    reportErrorLocked(error)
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
        guard width > 0, height > 0 else { return }

        queue.async { [weak self] in
            guard let self, self.isActive else { return }

            if self.session == nil
                || self.needsSessionReset
                || self.currentWidth != width
                || self.currentHeight != height {
                self.currentWidth = width
                self.currentHeight = height
                self.invalidateLocked()
                do {
                    try self.createSessionLocked()
                } catch {
                    self.reportErrorLocked(error)
                    return
                }
            }

            let effectivePtsUs = Self.nextMonotonicPtsUs(candidate: ptsUs, last: self.lastEncodedPtsUs)
            self.lastEncodedPtsUs = effectivePtsUs

            let frameDuration: CMTime
            if duration.isValid && duration.isNumeric && duration.seconds > 0 {
                frameDuration = duration
            } else {
                frameDuration = CMTime(value: 1, timescale: self.currentFps)
            }

            let status = self.encodeFrameLocked(
                pixelBuffer: pixelBuffer,
                ptsUs: effectivePtsUs,
                duration: frameDuration,
                forceKeyframe: self.forceNextKeyframe
            )
            self.forceNextKeyframe = false

            if status != noErr {
                // Hardware VTCompressionSession can be invalidated across lens switches,
                // permission prompts, or app transitions. Recreate once and retry seamlessly.
                self.invalidateLocked()
                do {
                    try self.createSessionLocked()
                    self.lastEncodedPtsUs = effectivePtsUs
                    let retryStatus = self.encodeFrameLocked(
                        pixelBuffer: pixelBuffer,
                        ptsUs: effectivePtsUs,
                        duration: frameDuration,
                        forceKeyframe: true
                    )
                    self.forceNextKeyframe = false
                    if retryStatus != noErr {
                        self.needsSessionReset = true
                        self.reportErrorLocked(H264EncoderError.encodingFailed(retryStatus))
                    }
                } catch {
                    self.needsSessionReset = true
                    self.reportErrorLocked(error)
                }
            }
        }
    }

    public func stop() {
        queue.sync {
            isActive = false
            invalidateLocked()
        }
    }

    private func encodeFrameLocked(
        pixelBuffer: CVPixelBuffer,
        ptsUs: UInt64,
        duration: CMTime,
        forceKeyframe: Bool
    ) -> OSStatus {
        guard let session else { return kVTInvalidSessionErr }

        let pts = CMTime(value: Int64(ptsUs), timescale: 1_000_000)
        var frameProperties: CFDictionary?
        if forceKeyframe {
            frameProperties = [
                kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any,
            ] as CFDictionary
        }

        var infoFlags = VTEncodeInfoFlags()
        return VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProperties,
            sourceFrameRefcon: nil,
            infoFlagsOut: &infoFlags
        )
    }

    private func reportErrorLocked(_ error: Error) {
        let now = CFAbsoluteTimeGetCurrent()
        if (now - lastErrorReportTime) >= 1.5 {
            lastErrorReportTime = now
            onError?(error)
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
        if VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel) != noErr {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: currentFps))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: maxKeyframeInterval))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: keyframeIntervalSeconds))

        session = created
        needsSessionReset = false
        lastEncodedPtsUs = nil
        applyRateControlLocked()
        forceNextKeyframe = true
        VTCompressionSessionPrepareToEncodeFrames(created)
    }

    private func applyRateControlLocked() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: currentBitrateBps))

        let maxBytesPerSecond = max(125_000, Int(Double(currentBitrateBps) / 8.0 * 1.5))
        let dataRateLimits = [NSNumber(value: Double(maxBytesPerSecond)), NSNumber(value: 1.0)] as CFArray
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits)
    }

    private func invalidateLocked() {
        lastEncodedPtsUs = nil
        needsSessionReset = false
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
        if status != noErr {
            queue.async { [weak self] in
                self?.needsSessionReset = true
            }
            return
        }
        guard !infoFlags.contains(.frameDropped),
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
