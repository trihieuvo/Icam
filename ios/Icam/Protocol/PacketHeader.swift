import Foundation

public enum StreamKind: UInt8, Equatable, Sendable {
    case video = 1
    case audio = 2
    case control = 3
    case heartbeat = 4
}

public enum Codec: UInt8, Equatable, Sendable {
    case none = 0
    case h264AnnexB = 1
    case hevcAnnexB = 2
    case pcmS16Le = 16
    case opus = 17
    case jsonUtf8 = 32

    public func matches(kind: StreamKind) -> Bool {
        switch (kind, self) {
        case (.video, .h264AnnexB), (.video, .hevcAnnexB):
            return true
        case (.audio, .pcmS16Le), (.audio, .opus):
            return true
        case (.control, .jsonUtf8):
            return true
        case (.heartbeat, .none):
            return true
        default:
            return false
        }
    }
}

public enum PacketProtocolError: Error, Equatable {
    case bufferTooShort
    case invalidMagic
    case unsupportedVersion(UInt8)
    case unknownStreamKind(UInt8)
    case unknownCodec(UInt8)
    case codecKindMismatch
    case payloadTooLarge(UInt32)
}

public struct PacketHeader: Equatable, Sendable {
    public static let magic: [UInt8] = [0x49, 0x43, 0x41, 0x4D] // "ICAM"
    public static let protocolVersion: UInt8 = 1
    public static let headerSize: Int = 24
    public static let maxPayloadLen: UInt32 = 16 * 1024 * 1024

    public static let flagKeyframe: UInt8 = 0x01
    public static let flagConfig: UInt8 = 0x02
    public static let flagEndOfStream: UInt8 = 0x04

    public var version: UInt8
    public var kind: StreamKind
    public var codec: Codec
    public var flags: UInt8
    public var sequence: UInt32
    public var ptsUs: UInt64
    public var payloadLen: UInt32

    public init(
        version: UInt8 = PacketHeader.protocolVersion,
        kind: StreamKind,
        codec: Codec,
        flags: UInt8 = 0,
        sequence: UInt32,
        ptsUs: UInt64,
        payloadLen: UInt32
    ) {
        self.version = version
        self.kind = kind
        self.codec = codec
        self.flags = flags
        self.sequence = sequence
        self.ptsUs = ptsUs
        self.payloadLen = payloadLen
    }

    public func validate() throws {
        guard version == Self.protocolVersion else {
            throw PacketProtocolError.unsupportedVersion(version)
        }
        guard codec.matches(kind: kind) else {
            throw PacketProtocolError.codecKindMismatch
        }
        guard payloadLen <= Self.maxPayloadLen else {
            throw PacketProtocolError.payloadTooLarge(payloadLen)
        }
    }

    public func encode() throws -> Data {
        try validate()
        var data = Data(capacity: Self.headerSize)
        data.append(contentsOf: Self.magic)
        data.append(version)
        data.append(kind.rawValue)
        data.append(codec.rawValue)
        data.append(flags)

        var seqBE = sequence.bigEndian
        var ptsBE = ptsUs.bigEndian
        var lenBE = payloadLen.bigEndian
        withUnsafeBytes(of: &seqBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &ptsBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenBE) { data.append(contentsOf: $0) }
        return data
    }

    public static func decode(from data: Data) throws -> PacketHeader {
        guard data.count >= headerSize else {
            throw PacketProtocolError.bufferTooShort
        }
        let bytes = [UInt8](data.prefix(headerSize))
        guard Array(bytes[0..<4]) == magic else {
            throw PacketProtocolError.invalidMagic
        }
        let version = bytes[4]
        guard version == protocolVersion else {
            throw PacketProtocolError.unsupportedVersion(version)
        }
        guard let kind = StreamKind(rawValue: bytes[5]) else {
            throw PacketProtocolError.unknownStreamKind(bytes[5])
        }
        guard let codec = Codec(rawValue: bytes[6]) else {
            throw PacketProtocolError.unknownCodec(bytes[6])
        }
        let flags = bytes[7]
        let sequence = readBigEndianUInt32(bytes, offset: 8)
        let ptsUs = readBigEndianUInt64(bytes, offset: 12)
        let payloadLen = readBigEndianUInt32(bytes, offset: 20)

        let header = PacketHeader(
            version: version,
            kind: kind,
            codec: codec,
            flags: flags,
            sequence: sequence,
            ptsUs: ptsUs,
            payloadLen: payloadLen
        )
        try header.validate()
        return header
    }

    private static func readBigEndianUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readBigEndianUInt64(_ bytes: [UInt8], offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 {
            value = (value << 8) | UInt64(bytes[offset + index])
        }
        return value
    }
}
