import XCTest
@testable import Icam

final class PacketHeaderTests: XCTestCase {
    private let crossLanguageVector: [UInt8] = [
        0x49, 0x43, 0x41, 0x4D, // "ICAM"
        0x01, // version = 1
        0x01, // kind = Video
        0x01, // codec = H264AnnexB
        0x03, // flags = KEYFRAME | CONFIG
        0x00, 0x00, 0x00, 0x2A, // sequence = 42
        0x00, 0x00, 0x00, 0x00, 0x00, 0x0F, 0x42, 0x40, // pts_us = 1_000_000
        0x00, 0x00, 0x04, 0x00, // payload_len = 1024
    ]

    func testMatchesCrossLanguageVector() throws {
        let header = PacketHeader(
            kind: .video,
            codec: .h264AnnexB,
            flags: PacketHeader.flagKeyframe | PacketHeader.flagConfig,
            sequence: 42,
            ptsUs: 1_000_000,
            payloadLen: 1024
        )

        let encoded = try header.encode()
        XCTAssertEqual(encoded.count, PacketHeader.headerSize)
        XCTAssertEqual([UInt8](encoded), crossLanguageVector)

        let decoded = try PacketHeader.decode(from: Data(crossLanguageVector))
        XCTAssertEqual(decoded, header)
    }

    func testRoundTripsAllStreamKinds() throws {
        let cases: [(StreamKind, Codec, UInt32)] = [
            (.video, .h264AnnexB, 4096),
            (.video, .hevcAnnexB, 8192),
            (.audio, .pcmS16Le, 960),
            (.audio, .opus, 120),
            (.control, .jsonUtf8, 256),
            (.heartbeat, .none, 0),
        ]

        for (index, item) in cases.enumerated() {
            let header = PacketHeader(
                kind: item.0,
                codec: item.1,
                flags: index == 0 ? PacketHeader.flagKeyframe : 0,
                sequence: UInt32(index + 1),
                ptsUs: UInt64(index) * 33_333,
                payloadLen: item.2
            )
            let encoded = try header.encode()
            let decoded = try PacketHeader.decode(from: encoded)
            XCTAssertEqual(decoded, header)
        }
    }

    func testRejectsBufferTooShort() {
        XCTAssertThrowsError(try PacketHeader.decode(from: Data(crossLanguageVector.prefix(12)))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .bufferTooShort)
        }
    }

    func testRejectsInvalidMagic() {
        var bytes = crossLanguageVector
        bytes[0] = 0x58
        XCTAssertThrowsError(try PacketHeader.decode(from: Data(bytes))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .invalidMagic)
        }
    }

    func testRejectsUnsupportedVersion() {
        var bytes = crossLanguageVector
        bytes[4] = 99
        XCTAssertThrowsError(try PacketHeader.decode(from: Data(bytes))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .unsupportedVersion(99))
        }
    }

    func testRejectsUnknownStreamKind() {
        var bytes = crossLanguageVector
        bytes[5] = 0x7F
        XCTAssertThrowsError(try PacketHeader.decode(from: Data(bytes))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .unknownStreamKind(0x7F))
        }
    }

    func testRejectsUnknownCodec() {
        var bytes = crossLanguageVector
        bytes[6] = 0xFE
        XCTAssertThrowsError(try PacketHeader.decode(from: Data(bytes))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .unknownCodec(0xFE))
        }
    }

    func testRejectsCodecKindMismatch() {
        let header = PacketHeader(
            kind: .video,
            codec: .opus,
            sequence: 1,
            ptsUs: 0,
            payloadLen: 16
        )
        XCTAssertThrowsError(try header.encode()) { error in
            XCTAssertEqual(error as? PacketProtocolError, .codecKindMismatch)
        }
    }

    func testRejectsPayloadTooLarge() {
        let header = PacketHeader(
            kind: .video,
            codec: .h264AnnexB,
            sequence: 1,
            ptsUs: 0,
            payloadLen: PacketHeader.maxPayloadLen + 1
        )
        XCTAssertThrowsError(try header.encode()) { error in
            XCTAssertEqual(error as? PacketProtocolError, .payloadTooLarge(PacketHeader.maxPayloadLen + 1))
        }
    }
}
