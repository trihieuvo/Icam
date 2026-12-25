import XCTest
@testable import Icam

final class AnnexBFormatterTests: XCTestCase {
    func testConvertsFourByteLengthPrefixedNALs() throws {
        // NAL 1: non-IDR slice [0x41, 0x9A, 0x01] (len 3)
        // NAL 2: AUD [0x09, 0xF0] (len 2)
        let avcc = Data([
            0x00, 0x00, 0x00, 0x03, 0x41, 0x9A, 0x01,
            0x00, 0x00, 0x00, 0x02, 0x09, 0xF0,
        ])

        let annexB = try AnnexBFormatter.format(avccData: avcc)
        let expected: [UInt8] = [
            0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x01,
            0x00, 0x00, 0x00, 0x01, 0x09, 0xF0,
        ]
        XCTAssertEqual([UInt8](annexB), expected)
        XCTAssertFalse(AnnexBFormatter.containsIDR(annexBData: annexB))
    }

    func testPrependsSpsAndPpsBeforeIDR() throws {
        let sps = Data([0x67, 0x64, 0x00, 0x28])
        let pps = Data([0x68, 0xEE, 0x3C, 0x80])
        let idrAvcc = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])

        let annexB = try AnnexBFormatter.format(
            avccData: idrAvcc,
            lengthHeaderSize: 4,
            parameterSets: [sps, pps],
            prependParameterSets: true
        )

        let expected: [UInt8] = [
            0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x28,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xEE, 0x3C, 0x80,
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84,
        ]
        XCTAssertEqual([UInt8](annexB), expected)
        XCTAssertTrue(AnnexBFormatter.containsIDR(annexBData: annexB))
    }

    func testDoesNotPrependParameterSetsWhenFlagIsFalse() throws {
        let sps = Data([0x67, 0x64])
        let avcc = Data([0x00, 0x00, 0x00, 0x02, 0x41, 0x9A])

        let annexB = try AnnexBFormatter.format(
            avccData: avcc,
            parameterSets: [sps],
            prependParameterSets: false
        )
        XCTAssertEqual([UInt8](annexB), [0x00, 0x00, 0x00, 0x01, 0x41, 0x9A])
    }

    func testSkipsZeroLengthNALUnits() throws {
        let avcc = Data([
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x02, 0x41, 0x01,
        ])
        let annexB = try AnnexBFormatter.format(avccData: avcc)
        XCTAssertEqual([UInt8](annexB), [0x00, 0x00, 0x00, 0x01, 0x41, 0x01])
    }

    func testSupportsTwoByteLengthHeader() throws {
        let avcc = Data([0x00, 0x02, 0x65, 0x01])
        let annexB = try AnnexBFormatter.format(avccData: avcc, lengthHeaderSize: 2)
        XCTAssertEqual([UInt8](annexB), [0x00, 0x00, 0x00, 0x01, 0x65, 0x01])
        XCTAssertTrue(AnnexBFormatter.containsIDR(annexBData: annexB))
    }

    func testContainsIDRDetectsThreeByteStartCode() {
        let data = Data([0x00, 0x00, 0x01, 0x65, 0x88])
        XCTAssertTrue(AnnexBFormatter.containsIDR(annexBData: data))
    }

    func testRejectsInvalidLengthHeaderSize() {
        XCTAssertThrowsError(try AnnexBFormatter.format(avccData: Data([0x01, 0x02]), lengthHeaderSize: 3)) { error in
            XCTAssertEqual(error as? AnnexBFormatterError, .invalidLengthHeaderSize(3))
        }
    }

    func testRejectsTruncatedLengthField() {
        XCTAssertThrowsError(try AnnexBFormatter.format(avccData: Data([0x00, 0x00]))) { error in
            XCTAssertEqual(error as? AnnexBFormatterError, .truncatedLengthField(offset: 0))
        }
    }

    func testRejectsTruncatedNALPayload() {
        let avcc = Data([0x00, 0x00, 0x00, 0x05, 0x65, 0x01])
        XCTAssertThrowsError(try AnnexBFormatter.format(avccData: avcc)) { error in
            XCTAssertEqual(
                error as? AnnexBFormatterError,
                .truncatedNALPayload(offset: 4, expected: 5, available: 2)
            )
        }
    }
}
