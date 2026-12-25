import XCTest
@testable import Icam

final class AudioPcmConverterTests: XCTestCase {
    func testConvertsFloat32ToLittleEndianS16WithClamping() {
        let samples: [Float] = [0.0, 1.0, -1.0, 2.5, -2.5]
        let pcm = AudioPcmConverter.convertFloat32ToS16Le(samples)

        let expected: [UInt8] = [
            0x00, 0x00, // 0
            0xFF, 0x7F, // 32767
            0x00, 0x80, // -32768
            0xFF, 0x7F, // clamped +1.0
            0x00, 0x80, // clamped -1.0
        ]
        XCTAssertEqual([UInt8](pcm), expected)
    }

    func testDownmixesStereoInterleavedToMono() {
        let stereo: [Float] = [0.5, -0.5, 1.0, 0.0, -0.4, -0.6]
        let mono = AudioPcmConverter.downmixToMono(interleaved: stereo, channelCount: 2)
        XCTAssertEqual(mono.count, 3)
        XCTAssertEqual(mono[0], 0.0, accuracy: 0.0001)
        XCTAssertEqual(mono[1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(mono[2], -0.5, accuracy: 0.0001)
    }

    func testDownmixLeavesMonoUnchanged() {
        let input: [Float] = [0.1, 0.2, -0.3]
        XCTAssertEqual(AudioPcmConverter.downmixToMono(interleaved: input, channelCount: 1), input)
    }

    func testComputePeakLevelSilenceAndEmpty() {
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: Data()), 0.0, accuracy: 0.0001)
        let silence = Data(repeating: 0, count: 16)
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: silence), 0.0, accuracy: 0.0001)
    }

    func testComputePeakLevelFullScaleAndHalfScale() {
        let negFull = AudioPcmConverter.convertFloat32ToS16Le([0.0, -1.0, 0.25])
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: negFull), 1.0, accuracy: 0.0001)

        let posFull = AudioPcmConverter.convertFloat32ToS16Le([0.0, 1.0])
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: posFull), 32767.0 / 32768.0, accuracy: 0.0001)

        let half = AudioPcmConverter.convertFloat32ToS16Le([0.5, -0.25])
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: half), 0.5, accuracy: 0.001)
    }

    func testComputePeakLevelOddByteCountDoesNotCrash() {
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: Data([0xFF])), 0.0, accuracy: 0.0001)
        // First sample is -32768 (0x00, 0x80), trailing odd byte 0x7F is ignored.
        let oddSample = Data([0x00, 0x80, 0x7F])
        XCTAssertEqual(AudioPcmConverter.computePeakLevel(pcmS16Le: oddSample), 1.0, accuracy: 0.0001)
    }
}
