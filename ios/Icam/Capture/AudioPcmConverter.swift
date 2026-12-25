import Foundation
import AVFoundation
import CoreMedia

/// Converts `CMSampleBuffer` audio samples into raw 48 kHz mono signed 16-bit little-endian PCM (`PcmS16Le`).
public final class AudioPcmConverter: @unchecked Sendable {
    public static let targetSampleRate: Double = 48_000
    public static let targetChannels: AVAudioChannelCount = 1

    private let outputFormat: AVAudioFormat
    private var inputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    public init() {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: Self.targetChannels,
            interleaved: true
        ) else {
            fatalError("Failed to create target 48kHz mono Int16 AVAudioFormat")
        }
        self.outputFormat = format
    }

    /// Converts an input `CMSampleBuffer` into raw `PcmS16Le` bytes.
    public func convert(sampleBuffer: CMSampleBuffer) -> Data? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }

        guard let sourceFormat = AVAudioFormat(streamDescription: asbdPointer) else {
            return nil
        }

        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(frameCount)
        ) else {
            return nil
        }

        inputBuffer.frameLength = AVAudioFrameCount(frameCount)

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: inputBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else {
            return nil
        }

        // Fast path: already 48 kHz mono Int16 PCM — copy directly without AVAudioConverter priming delay.
        if sourceFormat.sampleRate == Self.targetSampleRate,
           sourceFormat.channelCount == Self.targetChannels,
           sourceFormat.commonFormat == .pcmFormatInt16,
           let int16ChannelData = inputBuffer.int16ChannelData {
            return Self.encodeInt16SamplesToLittleEndianData(
                pointer: int16ChannelData[0],
                count: Int(inputBuffer.frameLength)
            )
        }

        if inputFormat != sourceFormat || converter == nil {
            inputFormat = sourceFormat
            converter = AVAudioConverter(from: sourceFormat, to: outputFormat)
            converter?.primeMethod = .none
        }

        guard let converter else {
            return nil
        }

        let sampleRateRatio = outputFormat.sampleRate / max(1.0, sourceFormat.sampleRate)
        let outputCapacity = AVAudioFrameCount(ceil(Double(frameCount) * sampleRateRatio)) + 64

        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: outputCapacity
        ) else {
            return nil
        }

        var error: NSError?
        var providedInput = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if providedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            providedInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard error == nil,
              status == .haveData || status == .inputRanDry || status == .endOfStream,
              outputBuffer.frameLength > 0,
              let int16ChannelData = outputBuffer.int16ChannelData else {
            return nil
        }

        let sampleCount = Int(outputBuffer.frameLength) * Int(Self.targetChannels)
        let pointer = int16ChannelData[0]
        return Self.encodeInt16SamplesToLittleEndianData(pointer: pointer, count: sampleCount)
    }

    public func reset() {
        inputFormat = nil
        converter = nil
    }

    /// Pure Swift helper for unit testing and cross-platform little-endian serialization.
    public static func convertFloat32ToS16Le(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = clamped < 0 ? clamped * 32768.0 : clamped * 32767.0
            let int16Value = Int16(max(Int32(Int16.min), min(Int32(Int16.max), Int32(scaled.rounded()))))
            var littleEndian = int16Value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Downmixes interleaved multi-channel float samples into mono by averaging each frame.
    public static func downmixToMono(interleaved: [Float], channelCount: Int) -> [Float] {
        guard channelCount > 1 else { return interleaved }
        let frameCount = interleaved.count / channelCount
        guard frameCount > 0 else { return [] }

        var mono = [Float]()
        mono.reserveCapacity(frameCount)
        let invChannels = 1.0 / Float(channelCount)

        for frame in 0..<frameCount {
            var sum: Float = 0
            let base = frame * channelCount
            for ch in 0..<channelCount {
                sum += interleaved[base + ch]
            }
            mono.append(sum * invChannels)
        }
        return mono
    }

    /// Computes normalized peak amplitude (`0.0 ... 1.0`) from signed 16-bit little-endian PCM bytes.
    /// Any trailing odd byte is safely ignored.
    public static func computePeakLevel(pcmS16Le: Data) -> Float {
        let sampleCount = pcmS16Le.count / 2
        guard sampleCount > 0 else { return 0.0 }

        var maxMagnitude: Int32 = 0
        pcmS16Le.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            for index in 0..<sampleCount {
                let low = UInt16(base[index * 2])
                let high = UInt16(base[index * 2 + 1])
                let sample = Int16(bitPattern: low | (high << 8))
                let magnitude = abs(Int32(sample))
                if magnitude > maxMagnitude {
                    maxMagnitude = magnitude
                }
            }
        }

        return min(1.0, Float(maxMagnitude) / 32768.0)
    }

    private static func encodeInt16SamplesToLittleEndianData(
        pointer: UnsafeMutablePointer<Int16>,
        count: Int
    ) -> Data {
        if Int16(1).littleEndian == 1 {
            return Data(bytes: pointer, count: count * MemoryLayout<Int16>.size)
        }
        var data = Data(capacity: count * 2)
        for index in 0..<count {
            var littleEndian = pointer[index].littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
