import XCTest
@testable import Icam

final class FrameStreamDecoderTests: XCTestCase {
    private func makeFrame(
        kind: StreamKind,
        codec: Codec,
        flags: UInt8 = 0,
        sequence: UInt32,
        ptsUs: UInt64,
        payload: Data
    ) throws -> Data {
        let header = PacketHeader(
            kind: kind,
            codec: codec,
            flags: flags,
            sequence: sequence,
            ptsUs: ptsUs,
            payloadLen: UInt32(payload.count)
        )
        var bytes = try header.encode()
        bytes.append(payload)
        return bytes
    }

    func testDecodesExtremeOneByteFragmentation() throws {
        let controlPayload = Data(#"{"type":"request_keyframe"}"#.utf8)
        let videoPayload = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21])
        var stream = try makeFrame(
            kind: .control,
            codec: .jsonUtf8,
            sequence: 1,
            ptsUs: 100,
            payload: controlPayload
        )
        stream.append(
            try makeFrame(
                kind: .video,
                codec: .h264AnnexB,
                flags: PacketHeader.flagKeyframe,
                sequence: 2,
                ptsUs: 33_333,
                payload: videoPayload
            )
        )

        var decoder = FrameStreamDecoder()
        var decodedFrames: [DecodedFrame] = []

        for byte in stream {
            let chunk = try decoder.append(Data([byte]))
            decodedFrames.append(contentsOf: chunk)
        }

        XCTAssertEqual(decoder.bufferedByteCount, 0)
        XCTAssertEqual(decodedFrames.count, 2)
        XCTAssertEqual(decodedFrames[0].header.kind, .control)
        XCTAssertEqual(decodedFrames[0].header.sequence, 1)
        XCTAssertEqual(decodedFrames[0].payload, controlPayload)
        XCTAssertEqual(decodedFrames[1].header.kind, .video)
        XCTAssertEqual(decodedFrames[1].header.sequence, 2)
        XCTAssertEqual(decodedFrames[1].header.flags, PacketHeader.flagKeyframe)
        XCTAssertEqual(decodedFrames[1].payload, videoPayload)
    }

    func testDecodesThreeCoalescedFramesInSingleChunk() throws {
        let payload1 = Data(#"{"type":"set_dim_screen","payload":{"enabled":true}}"#.utf8)
        let payload2 = Data()
        let payload3 = Data([0x10, 0x20, 0x30, 0x40])

        var combined = try makeFrame(
            kind: .control,
            codec: .jsonUtf8,
            sequence: 10,
            ptsUs: 0,
            payload: payload1
        )
        combined.append(
            try makeFrame(
                kind: .heartbeat,
                codec: .none,
                sequence: 11,
                ptsUs: 500_000,
                payload: payload2
            )
        )
        combined.append(
            try makeFrame(
                kind: .audio,
                codec: .pcmS16Le,
                sequence: 12,
                ptsUs: 520_000,
                payload: payload3
            )
        )

        var decoder = FrameStreamDecoder()
        let frames = try decoder.append(combined)

        XCTAssertEqual(decoder.bufferedByteCount, 0)
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames[0].header.sequence, 10)
        XCTAssertEqual(frames[0].payload, payload1)
        XCTAssertEqual(frames[1].header.sequence, 11)
        XCTAssertEqual(frames[1].header.kind, .heartbeat)
        XCTAssertTrue(frames[1].payload.isEmpty)
        XCTAssertEqual(frames[2].header.sequence, 12)
        XCTAssertEqual(frames[2].payload, payload3)
    }

    func testDecodesEmptyHeartbeatPayload() throws {
        let heartbeat = try makeFrame(
            kind: .heartbeat,
            codec: .none,
            sequence: 7,
            ptsUs: 1_234_567,
            payload: Data()
        )

        var decoder = FrameStreamDecoder()
        let frames = try decoder.append(heartbeat)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].header.kind, .heartbeat)
        XCTAssertEqual(frames[0].header.codec, .none)
        XCTAssertEqual(frames[0].header.ptsUs, 1_234_567)
        XCTAssertEqual(frames[0].header.payloadLen, 0)
        XCTAssertEqual(frames[0].payload, Data())
    }

    func testRejectsInvalidMagic() {
        var bytes = [UInt8](repeating: 0, count: PacketHeader.headerSize)
        bytes[0] = 0x58 // 'X'
        bytes[1] = 0x59 // 'Y'
        bytes[2] = 0x5A // 'Z'
        bytes[3] = 0x21 // '!'

        var decoder = FrameStreamDecoder()
        XCTAssertThrowsError(try decoder.append(Data(bytes))) { error in
            XCTAssertEqual(error as? PacketProtocolError, .invalidMagic)
        }
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testRejectsOversizedPayloadLength() {
        var bytes: [UInt8] = [
            0x49, 0x43, 0x41, 0x4D, // "ICAM"
            0x01, // version
            0x01, // video
            0x01, // h264AnnexB
            0x00, // flags
            0x00, 0x00, 0x00, 0x01, // sequence
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // ptsUs
        ]
        let oversized = (PacketHeader.maxPayloadLen + 1).bigEndian
        withUnsafeBytes(of: oversized) { bytes.append(contentsOf: $0) }

        var decoder = FrameStreamDecoder()
        XCTAssertThrowsError(try decoder.append(Data(bytes))) { error in
            XCTAssertEqual(
                error as? PacketProtocolError,
                .payloadTooLarge(PacketHeader.maxPayloadLen + 1)
            )
        }
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testResetClearsBufferedPartialFrame() throws {
        let partial = try makeFrame(
            kind: .video,
            codec: .h264AnnexB,
            sequence: 1,
            ptsUs: 0,
            payload: Data([0x01, 0x02, 0x03, 0x04])
        ).prefix(10)

        var decoder = FrameStreamDecoder()
        let firstResult = try decoder.append(Data(partial))
        XCTAssertTrue(firstResult.isEmpty)
        XCTAssertEqual(decoder.bufferedByteCount, 10)

        decoder.reset()
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }
}
