import XCTest
@testable import Icam

final class UserPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "dev.trihieuvo.icam.tests.prefs.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testReturnsDefaultsWhenEmpty() {
        let prefs = UserPreferences(defaults: defaults)
        XCTAssertEqual(prefs.activeLens, .wide)
        XCTAssertEqual(prefs.activePreset, .p1080_30)
        XCTAssertEqual(prefs.bitrateBps, VideoPreset.p1080_30.defaultBitrateBps)
        XCTAssertTrue(prefs.audioEnabled)
        XCTAssertEqual(prefs.audioMode, .raw)
        XCTAssertEqual(prefs.orientation, .landscapeRight)
        XCTAssertFalse(prefs.mirrorFrontCamera)
    }

    func testPersistsAndReloadsAllPreferences() {
        let writer = UserPreferences(defaults: defaults)
        writer.activeLens = .ultraWide
        writer.activePreset = .p1080_60
        writer.bitrateBps = 12_500_000
        writer.audioEnabled = false
        writer.audioMode = .voiceChat
        writer.orientation = .portrait
        writer.mirrorFrontCamera = true

        let reader = UserPreferences(defaults: defaults)
        XCTAssertEqual(reader.activeLens, .ultraWide)
        XCTAssertEqual(reader.activePreset, .p1080_60)
        XCTAssertEqual(reader.bitrateBps, 12_500_000)
        XCTAssertFalse(reader.audioEnabled)
        XCTAssertEqual(reader.audioMode, .voiceChat)
        XCTAssertEqual(reader.orientation, .portrait)
        XCTAssertTrue(reader.mirrorFrontCamera)
    }

    func testClampsOutOfRangeBitrate() {
        let prefs = UserPreferences(defaults: defaults)
        prefs.bitrateBps = 100_000
        XCTAssertEqual(prefs.bitrateBps, UserPreferences.minBitrateBps)

        prefs.bitrateBps = 50_000_000
        XCTAssertEqual(prefs.bitrateBps, UserPreferences.maxBitrateBps)
    }

    func testFallsBackOnInvalidRawValues() {
        defaults.set("invalid_lens", forKey: UserPreferences.Keys.activeLens)
        defaults.set("4k120", forKey: UserPreferences.Keys.activePreset)
        defaults.set("spatial", forKey: UserPreferences.Keys.audioMode)
        defaults.set("upside_down", forKey: UserPreferences.Keys.orientation)

        let prefs = UserPreferences(defaults: defaults)
        XCTAssertEqual(prefs.activeLens, .wide)
        XCTAssertEqual(prefs.activePreset, .p1080_30)
        XCTAssertEqual(prefs.audioMode, .raw)
        XCTAssertEqual(prefs.orientation, .landscapeRight)
    }

    func testResetAllRestoresDefaults() {
        let prefs = UserPreferences(defaults: defaults)
        prefs.activeLens = .telephoto
        prefs.activePreset = .p720_30
        prefs.bitrateBps = 3_000_000
        prefs.audioEnabled = false
        prefs.audioMode = .voiceChat
        prefs.orientation = .landscapeLeft
        prefs.mirrorFrontCamera = true

        prefs.resetAll()

        XCTAssertEqual(prefs.activeLens, .wide)
        XCTAssertEqual(prefs.activePreset, .p1080_30)
        XCTAssertEqual(prefs.bitrateBps, VideoPreset.p1080_30.defaultBitrateBps)
        XCTAssertTrue(prefs.audioEnabled)
        XCTAssertEqual(prefs.audioMode, .raw)
        XCTAssertEqual(prefs.orientation, .landscapeRight)
        XCTAssertFalse(prefs.mirrorFrontCamera)
    }
}
