import Foundation
import CoreGraphics

public enum CameraLens: String, Codable, CaseIterable, Identifiable, Sendable {
    case ultraWide = "ultra_wide"
    case wide = "wide"
    case telephoto = "telephoto"
    case front = "front"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .ultraWide: return "0.5x"
        case .wide: return "1x"
        case .telephoto: return "3x"
        case .front: return "Front"
        }
    }

    public var displayName: String {
        switch self {
        case .ultraWide: return "Siêu rộng (0.5x)"
        case .wide: return "Chính (1x)"
        case .telephoto: return "Tele (2x/3x)"
        case .front: return "Trước"
        }
    }
}

public enum VideoPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case p720_30 = "720p30"
    case p1080_30 = "1080p30"
    case p1080_60 = "1080p60"

    public var id: String { rawValue }

    public var width: Int32 {
        switch self {
        case .p720_30: return 1280
        case .p1080_30, .p1080_60: return 1920
        }
    }

    public var height: Int32 {
        switch self {
        case .p720_30: return 720
        case .p1080_30, .p1080_60: return 1080
        }
    }

    public var fps: Int32 {
        switch self {
        case .p720_30, .p1080_30: return 30
        case .p1080_60: return 60
        }
    }

    public var defaultBitrateBps: Int {
        switch self {
        case .p720_30: return 4_000_000
        case .p1080_30: return 6_000_000
        case .p1080_60: return 10_000_000
        }
    }

    public var displayName: String { rawValue }
}

public enum AudioMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case raw = "raw"
    case voiceChat = "voice_chat"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .raw: return "RAW 48kHz"
        case .voiceChat: return "Lọc ồn giọng nói"
        }
    }
}

public enum StreamOrientation: String, Codable, CaseIterable, Identifiable, Sendable {
    case landscapeRight = "landscape_right"
    case landscapeLeft = "landscape_left"
    case portrait = "portrait"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .landscapeRight: return "Ngang phải"
        case .landscapeLeft: return "Ngang trái"
        case .portrait: return "Dọc"
        }
    }

    /// Rotation angle in degrees for AVCaptureConnection.videoRotationAngle (iOS 17+).
    public var videoRotationAngle: CGFloat {
        switch self {
        case .landscapeRight: return 0
        case .portrait: return 90
        case .landscapeLeft: return 180
        }
    }

    public var isPortrait: Bool {
        self == .portrait
    }
}

public struct HelloPayload: Codable, Equatable, Sendable {
    public var deviceName: String
    public var protocolVersion: UInt8
    public var appVersion: String
    public var availableLenses: [CameraLens]
    public var activeLens: CameraLens
    public var preset: VideoPreset
    public var bitrateBps: Int
    public var audioEnabled: Bool
    public var audioMode: AudioMode
    public var audioSampleRate: Int
    public var audioChannels: Int
    public var orientation: StreamOrientation

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case protocolVersion = "protocol_version"
        case appVersion = "app_version"
        case availableLenses = "available_lenses"
        case activeLens = "active_lens"
        case preset
        case bitrateBps = "bitrate_bps"
        case audioEnabled = "audio_enabled"
        case audioMode = "audio_mode"
        case audioSampleRate = "audio_sample_rate"
        case audioChannels = "audio_channels"
        case orientation
    }

    public init(
        deviceName: String,
        protocolVersion: UInt8 = PacketHeader.protocolVersion,
        appVersion: String,
        availableLenses: [CameraLens],
        activeLens: CameraLens,
        preset: VideoPreset,
        bitrateBps: Int,
        audioEnabled: Bool,
        audioMode: AudioMode,
        audioSampleRate: Int = 48_000,
        audioChannels: Int = 1,
        orientation: StreamOrientation = .landscapeRight
    ) {
        self.deviceName = deviceName
        self.protocolVersion = protocolVersion
        self.appVersion = appVersion
        self.availableLenses = availableLenses
        self.activeLens = activeLens
        self.preset = preset
        self.bitrateBps = bitrateBps
        self.audioEnabled = audioEnabled
        self.audioMode = audioMode
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.orientation = orientation
    }
}

public struct SetCameraPayload: Codable, Equatable, Sendable {
    public var lens: CameraLens?
    public var focusExposureLocked: Bool?
    public var mirrorFront: Bool?
    public var orientation: StreamOrientation?

    enum CodingKeys: String, CodingKey {
        case lens
        case focusExposureLocked = "focus_exposure_locked"
        case mirrorFront = "mirror_front"
        case orientation
    }

    public init(
        lens: CameraLens? = nil,
        focusExposureLocked: Bool? = nil,
        mirrorFront: Bool? = nil,
        orientation: StreamOrientation? = nil
    ) {
        self.lens = lens
        self.focusExposureLocked = focusExposureLocked
        self.mirrorFront = mirrorFront
        self.orientation = orientation
    }
}

public struct SetVideoPayload: Codable, Equatable, Sendable {
    public var preset: VideoPreset?
    public var bitrateBps: Int?

    enum CodingKeys: String, CodingKey {
        case preset
        case bitrateBps = "bitrate_bps"
    }

    public init(preset: VideoPreset? = nil, bitrateBps: Int? = nil) {
        self.preset = preset
        self.bitrateBps = bitrateBps
    }
}

public struct SetAudioPayload: Codable, Equatable, Sendable {
    public var enabled: Bool?
    public var mode: AudioMode?

    public init(enabled: Bool? = nil, mode: AudioMode? = nil) {
        self.enabled = enabled
        self.mode = mode
    }
}

public struct SetDimScreenPayload: Codable, Equatable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

public struct StatusPayload: Codable, Equatable, Sendable {
    public var activeLens: CameraLens
    public var preset: VideoPreset
    public var fps: Double
    public var bitrateBps: Int
    public var audioEnabled: Bool
    public var audioMode: AudioMode
    public var dimScreen: Bool
    public var focusExposureLocked: Bool
    public var orientation: StreamOrientation
    public var droppedFrames: UInt64
    public var batteryPercent: Int?
    public var thermalState: String?

    enum CodingKeys: String, CodingKey {
        case activeLens = "active_lens"
        case preset
        case fps
        case bitrateBps = "bitrate_bps"
        case audioEnabled = "audio_enabled"
        case audioMode = "audio_mode"
        case dimScreen = "dim_screen"
        case focusExposureLocked = "focus_exposure_locked"
        case orientation
        case droppedFrames = "dropped_frames"
        case batteryPercent = "battery_percent"
        case thermalState = "thermal_state"
    }

    public init(
        activeLens: CameraLens,
        preset: VideoPreset,
        fps: Double,
        bitrateBps: Int,
        audioEnabled: Bool,
        audioMode: AudioMode,
        dimScreen: Bool,
        focusExposureLocked: Bool,
        orientation: StreamOrientation,
        droppedFrames: UInt64,
        batteryPercent: Int? = nil,
        thermalState: String? = nil
    ) {
        self.activeLens = activeLens
        self.preset = preset
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.audioEnabled = audioEnabled
        self.audioMode = audioMode
        self.dimScreen = dimScreen
        self.focusExposureLocked = focusExposureLocked
        self.orientation = orientation
        self.droppedFrames = droppedFrames
        self.batteryPercent = batteryPercent
        self.thermalState = thermalState
    }
}

public enum ControlMessageError: Error, Equatable {
    case unknownMessageType(String)
}

public enum ControlMessage: Equatable, Sendable {
    case hello(HelloPayload)
    case setCamera(SetCameraPayload)
    case setVideo(SetVideoPayload)
    case setAudio(SetAudioPayload)
    case setDimScreen(SetDimScreenPayload)
    case requestKeyframe
    case status(StatusPayload)

    public var typeName: String {
        switch self {
        case .hello: return "hello"
        case .setCamera: return "set_camera"
        case .setVideo: return "set_video"
        case .setAudio: return "set_audio"
        case .setDimScreen: return "set_dim_screen"
        case .requestKeyframe: return "request_keyframe"
        case .status: return "status"
        }
    }

    public func encodeJSON(sortedKeys: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if sortedKeys {
            encoder.outputFormatting = [.sortedKeys]
        }
        return try encoder.encode(self)
    }

    public static func decodeJSON(from data: Data) throws -> ControlMessage {
        try JSONDecoder().decode(ControlMessage.self, from: data)
    }
}

extension ControlMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "hello":
            self = .hello(try container.decode(HelloPayload.self, forKey: .payload))
        case "set_camera":
            self = .setCamera(try container.decode(SetCameraPayload.self, forKey: .payload))
        case "set_video":
            self = .setVideo(try container.decode(SetVideoPayload.self, forKey: .payload))
        case "set_audio":
            self = .setAudio(try container.decode(SetAudioPayload.self, forKey: .payload))
        case "set_dim_screen":
            self = .setDimScreen(try container.decode(SetDimScreenPayload.self, forKey: .payload))
        case "request_keyframe":
            self = .requestKeyframe
        case "status":
            self = .status(try container.decode(StatusPayload.self, forKey: .payload))
        default:
            throw ControlMessageError.unknownMessageType(type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(typeName, forKey: .type)

        switch self {
        case .hello(let payload):
            try container.encode(payload, forKey: .payload)
        case .setCamera(let payload):
            try container.encode(payload, forKey: .payload)
        case .setVideo(let payload):
            try container.encode(payload, forKey: .payload)
        case .setAudio(let payload):
            try container.encode(payload, forKey: .payload)
        case .setDimScreen(let payload):
            try container.encode(payload, forKey: .payload)
        case .requestKeyframe:
            break
        case .status(let payload):
            try container.encode(payload, forKey: .payload)
        }
    }
}
