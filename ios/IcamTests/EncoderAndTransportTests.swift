import XCTest
import Network
@testable import Icam

final class EncoderAndTransportTests: XCTestCase {
    func testEncoderErrorDescriptionIncludesOSStatus() {
        let createErr = H264EncoderError.sessionCreationFailed(-12902)
        XCTAssertTrue(createErr.localizedDescription.contains("-12902"))

        let encodeErr = H264EncoderError.encodingFailed(-12903)
        XCTAssertTrue(encodeErr.localizedDescription.contains("-12903"))
    }

    func testNextMonotonicPtsUsAdvancesOnDuplicateOrBackwardsTimestamps() {
        XCTAssertEqual(H264HardwareEncoder.nextMonotonicPtsUs(candidate: 0, last: nil), 0)
        XCTAssertEqual(H264HardwareEncoder.nextMonotonicPtsUs(candidate: 0, last: 0), 1)
        XCTAssertEqual(H264HardwareEncoder.nextMonotonicPtsUs(candidate: 0, last: 1), 2)
        XCTAssertEqual(H264HardwareEncoder.nextMonotonicPtsUs(candidate: 500, last: 1000), 1001)
        XCTAssertEqual(H264HardwareEncoder.nextMonotonicPtsUs(candidate: 33_333, last: 1001), 33_333)
    }

    func testBonjourOrLocalNetworkErrorClassification() {
        // kDNSServiceErr_NoAuth = -65555
        XCTAssertTrue(StreamServer.isBonjourOrLocalNetworkError(.dns(-65555)))
        // kDNSServiceErr_PolicyDenied = -65570
        XCTAssertTrue(StreamServer.isBonjourOrLocalNetworkError(.dns(-65570)))
        XCTAssertTrue(StreamServer.isBonjourOrLocalNetworkError(.posix(.EPERM)))
        XCTAssertTrue(StreamServer.isBonjourOrLocalNetworkError(.posix(.EACCES)))
        XCTAssertFalse(StreamServer.isBonjourOrLocalNetworkError(.posix(.EADDRINUSE)))
        XCTAssertTrue(StreamServer.isAddressInUseError(.posix(.EADDRINUSE)))
        XCTAssertFalse(StreamServer.isAddressInUseError(.dns(-65555)))
    }
}
