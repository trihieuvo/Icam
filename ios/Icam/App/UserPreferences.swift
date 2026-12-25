import Foundation

public final class UserPreferences {
    public enum Keys {
        public static let activeLens = "icam.pref.active_lens"
        public static let activePreset = "icam.pref.active_preset"
        public static let bitrateBps = "icam.pref.bitrate_bps"
        public static let audioEnabled = "icam.pref.audio_enabled"
        public static let audioMode = "icam.pref.audio_mode"
        public static let orientation = "icam.pref.orientation"
        public static let mirrorFrontCamera = "icam.pref.mirror_front_camera"
    }

    public static let minBitrateBps = 500_000
    public static let maxBitrateBps = 20_000_000

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var activeLens: CameraLens {
        get {
            guard let raw = defaults.string(forKey: Keys.activeLens),
                  let lens = CameraLens(rawValue: raw) else {
                return .wide
            }
            return lens
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.activeLens)
        }
    }

    public var activePreset: VideoPreset {
        get {
            guard let raw = defaults.string(forKey: Keys.activePreset),
                  let preset = VideoPreset(rawValue: raw) else {
                return .p1080_30
            }
            return preset
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.activePreset)
        }
    }

    public var bitrateBps: Int {
        get {
            guard defaults.object(forKey: Keys.bitrateBps) != nil else {
                return activePreset.defaultBitrateBps
            }
            let stored = defaults.integer(forKey: Keys.bitrateBps)
            return max(Self.minBitrateBps, min(Self.maxBitrateBps, stored))
        }
        set {
            let clamped = max(Self.minBitrateBps, min(Self.maxBitrateBps, newValue))
            defaults.set(clamped, forKey: Keys.bitrateBps)
        }
    }

    public var audioEnabled: Bool {
        get {
            guard defaults.object(forKey: Keys.audioEnabled) != nil else {
                return true
            }
            return defaults.bool(forKey: Keys.audioEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.audioEnabled)
        }
    }

    public var audioMode: AudioMode {
        get {
            guard let raw = defaults.string(forKey: Keys.audioMode),
                  let mode = AudioMode(rawValue: raw) else {
                return .raw
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.audioMode)
        }
    }

    public var orientation: StreamOrientation {
        get {
            guard let raw = defaults.string(forKey: Keys.orientation),
                  let value = StreamOrientation(rawValue: raw) else {
                return .landscapeRight
            }
            return value
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.orientation)
        }
    }

    public var mirrorFrontCamera: Bool {
        get {
            guard defaults.object(forKey: Keys.mirrorFrontCamera) != nil else {
                return false
            }
            return defaults.bool(forKey: Keys.mirrorFrontCamera)
        }
        set {
            defaults.set(newValue, forKey: Keys.mirrorFrontCamera)
        }
    }

    public func resetAll() {
        for key in [
            Keys.activeLens,
            Keys.activePreset,
            Keys.bitrateBps,
            Keys.audioEnabled,
            Keys.audioMode,
            Keys.orientation,
            Keys.mirrorFrontCamera,
        ] {
            defaults.removeObject(forKey: key)
        }
    }
}
