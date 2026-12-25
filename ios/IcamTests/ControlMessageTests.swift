import XCTest
@testable import Icam

final class ControlMessageTests: XCTestCase {
    func testRoundTripsHello() throws {
        let message = ControlMessage.hello(
            HelloPayload(
                deviceName: "iPhone 16 Pro",
                protocolVersion: PacketHeader.protocolVersion,
                appVersion: "0.1.0",
                availableLenses: [.ultraWide, .wide, .telephoto, .front],
                activeLens: .wide,
                preset: .p1080_60,
                bitrateBps: 10_000_000,
                audioEnabled: true,
                audioMode: .raw,
                audioSampleRate: 48_000,
                audioChannels: 1,
                orientation: .landscapeRight
            )
        )

        let data = try message.encodeJSON(sortedKeys: true)
        let decoded = try ControlMessage.decodeJSON(from: data)
        XCTAssertEqual(decoded, message)

        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(jsonObject["type"] as? String, "hello")
    }

    func testRoundTripsSetCameraFullAndPartial() throws {
        let full = ControlMessage.setCamera(
            SetCameraPayload(
                lens: .telephoto,
                focusExposureLocked: true,
                mirrorFront: false,
                orientation: .portrait
            )
        )
        XCTAssertEqual(try ControlMessage.decodeJSON(from: full.encodeJSON()), full)

        let partialJSON = Data(#"{"type":"set_camera","payload":{"lens":"ultra_wide"}}"#.utf8)
        let decodedPartial = try ControlMessage.decodeJSON(from: partialJSON)
        XCTAssertEqual(
            decodedPartial,
            .setCamera(SetCameraPayload(lens: .ultraWide, focusExposureLocked: nil, mirrorFront: nil, orientation: nil))
        )
    }

    func testRoundTripsSetVideo() throws {
        let message = ControlMessage.setVideo(SetVideoPayload(preset: .p720_30, bitrateBps: 4_500_000))
        let data = try message.encodeJSON()
        XCTAssertEqual(try ControlMessage.decodeJSON(from: data), message)
    }

    func testRoundTripsSetAudio() throws {
        let message = ControlMessage.setAudio(SetAudioPayload(enabled: false, mode: .voiceChat))
        let data = try message.encodeJSON()
        XCTAssertEqual(try ControlMessage.decodeJSON(from: data), message)
    }

    func testRoundTripsSetDimScreen() throws {
        let message = ControlMessage.setDimScreen(SetDimScreenPayload(enabled: true))
        let data = try message.encodeJSON()
        XCTAssertEqual(try ControlMessage.decodeJSON(from: data), message)
    }

    func testRoundTripsRequestKeyframe() throws {
        let message = ControlMessage.requestKeyframe
        let data = try message.encodeJSON()
        XCTAssertEqual(try ControlMessage.decodeJSON(from: data), message)

        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(jsonObject["type"] as? String, "request_keyframe")
        XCTAssertNil(jsonObject["payload"])
    }

    func testRoundTripsStatus() throws {
        let message = ControlMessage.status(
            StatusPayload(
                activeLens: .front,
                preset: .p1080_30,
                fps: 29.97,
                bitrateBps: 6_000_000,
                audioEnabled: true,
                audioMode: .raw,
                dimScreen: false,
                focusExposureLocked: true,
                orientation: .landscapeLeft,
                droppedFrames: 3
            )
        )
        let data = try message.encodeJSON()
        XCTAssertEqual(try ControlMessage.decodeJSON(from: data), message)
    }

    func testStatusWithBatteryAndThermalUsesSnakeCaseKeys() throws {
        let message = ControlMessage.status(
            StatusPayload(
                activeLens: .wide,
                preset: .p1080_60,
                fps: 60.0,
                bitrateBps: 10_000_000,
                audioEnabled: true,
                audioMode: .voiceChat,
                dimScreen: false,
                focusExposureLocked: false,
                orientation: .portrait,
                droppedFrames: 0,
                batteryPercent: 84,
                thermalState: "fair"
            )
        )

        let data = try message.encodeJSON(sortedKeys: true)
        let decoded = try ControlMessage.decodeJSON(from: data)
        XCTAssertEqual(decoded, message)

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap(root["payload"] as? [String: Any])
        XCTAssertEqual(payload["battery_percent"] as? Int, 84)
        XCTAssertEqual(payload["thermal_state"] as? String, "fair")
    }

    func testStatusDecodesLegacyPayloadWithoutBatteryOrThermal() throws {
        let legacyJSON = Data(
            #"""
            {
              "type": "status",
              "payload": {
                "active_lens": "wide",
                "preset": "720p30",
                "fps": 30.0,
                "bitrate_bps": 4000000,
                "audio_enabled": false,
                "audio_mode": "raw",
                "dim_screen": true,
                "focus_exposure_locked": false,
                "orientation": "landscape_right",
                "dropped_frames": 1
              }
            }
            """#.utf8
        )

        let decoded = try ControlMessage.decodeJSON(from: legacyJSON)
        guard case .status(let payload) = decoded else {
            return XCTFail("Expected status message")
        }
        XCTAssertNil(payload.batteryPercent)
        XCTAssertNil(payload.thermalState)
        XCTAssertEqual(payload.activeLens, .wide)
        XCTAssertEqual(payload.droppedFrames, 1)
    }

    func testRejectsUnknownType() {
        let badJSON = Data(#"{"type":"unknown_command","payload":{}}"#.utf8)
        XCTAssertThrowsError(try ControlMessage.decodeJSON(from: badJSON)) { error in
            XCTAssertEqual(error as? ControlMessageError, .unknownMessageType("unknown_command"))
        }
    }
}
