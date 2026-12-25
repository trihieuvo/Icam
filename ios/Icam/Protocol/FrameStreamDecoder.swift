import Foundation

public struct DecodedFrame: Equatable, Sendable {
    public let header: PacketHeader
    public let payload: Data

    public init(header: PacketHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }
}

/// Incremental TCP stream decoder that reassembles ICAM v1 frames across arbitrary chunk boundaries.
public struct FrameStreamDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public var bufferedByteCount: Int {
        buffer.count
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    public mutating func append(_ data: Data) throws -> [DecodedFrame] {
        if !data.isEmpty {
            buffer.append(data)
        }

        var frames: [DecodedFrame] = []
        while buffer.count >= PacketHeader.headerSize {
            let headerStart = buffer.startIndex
            let headerEnd = headerStart + PacketHeader.headerSize
            let header: PacketHeader
            do {
                header = try PacketHeader.decode(from: Data(buffer[headerStart..<headerEnd]))
            } catch {
                buffer.removeAll(keepingCapacity: false)
                throw error
            }

            let totalFrameLength = PacketHeader.headerSize + Int(header.payloadLen)
            guard buffer.count >= totalFrameLength else {
                break
            }

            let payloadStart = headerEnd
            let payloadEnd = headerStart + totalFrameLength
            let payload = header.payloadLen == 0 ? Data() : Data(buffer[payloadStart..<payloadEnd])
            buffer.removeFirst(totalFrameLength)
            if buffer.isEmpty {
                buffer = Data()
            }

            frames.append(DecodedFrame(header: header, payload: payload))
        }

        return frames
    }
}
