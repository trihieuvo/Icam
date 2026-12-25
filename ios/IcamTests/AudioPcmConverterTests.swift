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
}
