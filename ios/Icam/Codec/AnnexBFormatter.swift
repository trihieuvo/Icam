import Foundation

public enum AnnexBFormatterError: Error, Equatable {
    case invalidLengthHeaderSize(Int)
    case truncatedLengthField(offset: Int)
    case truncatedNALPayload(offset: Int, expected: Int, available: Int)
}

/// Pure Swift converter from AVCC length-prefixed H.264 NAL units into Annex-B (`00 00 00 01`) byte stream.
public enum AnnexBFormatter {
    public static let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    /// Converts an AVCC length-prefixed buffer into Annex-B format.
    /// When `prependParameterSets` is true, each non-empty parameter set (e.g. SPS, PPS)
    /// is emitted first with an Annex-B start code.
    public static func format(
        avccData: Data,
        lengthHeaderSize: Int = 4,
        parameterSets: [Data] = [],
        prependParameterSets: Bool = false
    ) throws -> Data {
        guard lengthHeaderSize == 1 || lengthHeaderSize == 2 || lengthHeaderSize == 4 else {
            throw AnnexBFormatterError.invalidLengthHeaderSize(lengthHeaderSize)
        }

        let estimatedExtra = startCode.count * (prependParameterSets ? parameterSets.count + 2 : 2)
        var output = Data(capacity: avccData.count + estimatedExtra)

        if prependParameterSets {
            for parameterSet in parameterSets where !parameterSet.isEmpty {
                output.append(contentsOf: startCode)
                output.append(parameterSet)
            }
        }

        let bytes = [UInt8](avccData)
        var offset = 0

        while offset < bytes.count {
            guard offset + lengthHeaderSize <= bytes.count else {
                throw AnnexBFormatterError.truncatedLengthField(offset: offset)
            }

            let nalLength = readBigEndianLength(bytes, offset: offset, size: lengthHeaderSize)
            offset += lengthHeaderSize

            guard offset + nalLength <= bytes.count else {
                throw AnnexBFormatterError.truncatedNALPayload(
                    offset: offset,
                    expected: nalLength,
                    available: bytes.count - offset
                )
            }

            if nalLength > 0 {
                output.append(contentsOf: startCode)
                output.append(contentsOf: bytes[offset..<(offset + nalLength)])
            }

            offset += nalLength
        }

        return output
    }

    /// Returns true if an Annex-B buffer contains an H.264 IDR slice (NAL unit type 5).
    public static func containsIDR(annexBData: Data) -> Bool {
        let bytes = [UInt8](annexBData)
        guard bytes.count >= 5 else { return false }

        var i = 0
        while i + 4 < bytes.count {
            if bytes[i] == 0x00, bytes[i + 1] == 0x00 {
                if bytes[i + 2] == 0x00, bytes[i + 3] == 0x01 {
                    let nalHeader = bytes[i + 4]
                    if (nalHeader & 0x1F) == 5 {
                        return true
                    }
                    i += 5
                    continue
                } else if bytes[i + 2] == 0x01 {
                    let nalHeader = bytes[i + 3]
                    if (nalHeader & 0x1F) == 5 {
                        return true
                    }
                    i += 4
                    continue
                }
            }
            i += 1
        }

        return false
    }

    private static func readBigEndianLength(_ bytes: [UInt8], offset: Int, size: Int) -> Int {
        var value = 0
        for index in 0..<size {
            value = (value << 8) | Int(bytes[offset + index])
        }
        return value
    }
}
