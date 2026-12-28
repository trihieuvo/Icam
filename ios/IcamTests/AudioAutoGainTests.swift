import XCTest
@testable import Icam

final class AudioAutoGainTests: XCTestCase {
    private func chunk(amplitude: Float) -> Data {
        let samples = (0..<960).map { $0 % 2 == 0 ? amplitude : -amplitude }
        return AudioPcmConverter.convertFloat32ToS16Le(samples)
    }

    private func peak(_ data: Data) -> Float {
        AudioPcmConverter.computePeakLevel(pcmS16Le: data)
    }

    func testBoostsQuietSpeechTowardsTarget() {
        var autoGain = AudioAutoGain()
        var output = Data()
        for _ in 0..<250 { output = autoGain.process(chunk(amplitude: 0.05)) } // 5 s
        XCTAssertEqual(peak(output), AudioAutoGain.targetPeak, accuracy: 0.02)
    }

    func testDropsGainImmediatelyOnLoudInput() {
        var autoGain = AudioAutoGain()
        for _ in 0..<250 { _ = autoGain.process(chunk(amplitude: 0.05)) }
        let output = autoGain.process(chunk(amplitude: 0.9))
        XCTAssertEqual(autoGain.gain, 1.0, accuracy: 0.001)
        XCTAssertEqual(peak(output), 0.9, accuracy: 0.01)
    }

    func testDoesNotChaseSilence() {
        var autoGain = AudioAutoGain()
        for _ in 0..<250 { _ = autoGain.process(chunk(amplitude: 0.001)) }
        XCTAssertEqual(autoGain.gain, 1.0, accuracy: 0.001)
    }

    func testNeverExceedsMaximumGain() {
        var autoGain = AudioAutoGain()
        for _ in 0..<500 { _ = autoGain.process(chunk(amplitude: 0.01)) }
        XCTAssertEqual(autoGain.gain, AudioAutoGain.maxGain, accuracy: 0.001)
    }

    func testEmptyInputIsUnchanged() {
        var autoGain = AudioAutoGain()
        XCTAssertEqual(autoGain.process(Data()), Data())
    }
}
