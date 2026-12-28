import Foundation

/// Automatic gain for 48 kHz mono S16LE chunks. The built-in mic delivers speech far below
/// full scale, so quiet input is boosted towards `targetPeak`. Gain drops at once on loud
/// input (no clipping) and recovers slowly (no pumping).
public struct AudioAutoGain: Sendable {
    public static let targetPeak: Float = 0.5        // about -6 dBFS
    public static let maxGain: Float = 12.0          // about +21.6 dB
    public static let noiseFloor: Float = 0.003      // about -50 dBFS: hold gain, do not chase noise
    private static let releasePerSecond: Float = 2.0 // +6 dB per second
    private static let sampleRate: Float = 48_000

    public private(set) var gain: Float = 1.0

    public init() {}

    public mutating func reset() {
        gain = 1.0
    }

    public mutating func process(_ pcmS16Le: Data) -> Data {
        let bytes = [UInt8](pcmS16Le)
        let count = bytes.count / 2
        guard count > 0 else { return pcmS16Le }

        var samples = [Float](repeating: 0, count: count)
        var peak: Float = 0
        for index in 0..<count {
            let raw = UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8)
            let value = Float(Int16(bitPattern: raw)) / 32_768.0
            samples[index] = value
            peak = max(peak, abs(value))
        }

        var startGain = gain
        if peak > Self.noiseFloor {
            let desired = min(Self.maxGain, max(1.0, Self.targetPeak / peak))
            if desired < gain {
                gain = desired
                startGain = desired
            } else {
                let seconds = Float(count) / Self.sampleRate
                gain = min(desired, gain * powf(Self.releasePerSecond, seconds))
            }
        }

        var output = Data(capacity: count * 2)
        let step = (gain - startGain) / Float(count)
        for index in 0..<count {
            let amplified = samples[index] * (startGain + step * Float(index + 1))
            let clamped = max(-1.0, min(1.0, amplified))
            let value = Int16(max(-32_768.0, min(32_767.0, (clamped * 32_768.0).rounded())))
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { output.append(contentsOf: $0) }
        }
        return output
    }
}
