import Foundation
import Network
import Darwin

public enum ServerConnectionState: Equatable, Sendable {
    case stopped
    case waiting(port: UInt16)
    case connected(endpoint: String)
    case failed(String)
}

public struct ServerTelemetry: Equatable, Sendable {
    public var fps: Double
    public var bitrateBps: Int
    public var sentVideoFrames: UInt64
    public var sentAudioPackets: UInt64
    public var droppedFrames: UInt64

    public init(
        fps: Double = 0,
        bitrateBps: Int = 0,
        sentVideoFrames: UInt64 = 0,
        sentAudioPackets: UInt64 = 0,
        droppedFrames: UInt64 = 0
    ) {
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.sentVideoFrames = sentVideoFrames
        self.sentAudioPackets = sentAudioPackets
        self.droppedFrames = droppedFrames
    }
}

/// TCP server listening on port `54321` with Bonjour `_icam._tcp` advertisement.
/// Supports both Wi-Fi LAN clients and USB `usbmuxd` tunnels connecting directly to port 54321.
public final class StreamServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 54321
    public static let bonjourServiceType = "_icam._tcp"
    private static let maxPendingBytes = 2 * 1024 * 1024
    private static let hardDropPendingBytes = 6 * 1024 * 1024

    public let port: UInt16

    private let queue = DispatchQueue(label: "dev.trihieuvo.icam.transport", qos: .userInteractive)
    private let pathMonitorQueue = DispatchQueue(label: "dev.trihieuvo.icam.network.monitor", qos: .utility)
    private var pathMonitor: NWPathMonitor?
    private var lastObservedIP: String?
    private var listener: NWListener?
    private var listenerGeneration: UInt64 = 0
    private var isServerDesiredRunning = false
    private var pendingRestartWorkItem: DispatchWorkItem?
    private var addressInUseRetries = 0
    private static let maxAddressInUseRetries = 5
    private var activeConnection: NWConnection?
    private var frameDecoder = FrameStreamDecoder()
    private var sequence: UInt32 = 0
    private var pendingSendBytes = 0
    private var waitingForKeyframe = false
    private var lastKeyframeRequestTime: CFAbsoluteTime = 0

    private var heartbeatTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var windowStartTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var windowBytesSent: Int = 0
    private var windowFramesSent: Int = 0
    private var totalVideoFrames: UInt64 = 0
    private var totalAudioPackets: UInt64 = 0
    private var totalDroppedFrames: UInt64 = 0

    public var helloProvider: (@Sendable () -> HelloPayload)?
    public var onControlMessage: (@Sendable (ControlMessage) -> Void)?
    public var onStateChange: (@Sendable (ServerConnectionState) -> Void)?
    public var onTelemetry: (@Sendable (ServerTelemetry) -> Void)?
    public var onKeyframeNeeded: (@Sendable () -> Void)?
    public var onNetworkIPChange: (@Sendable (String?) -> Void)?
    public var onBonjourStateChange: (@Sendable (Bool) -> Void)?

    public static func isBonjourOrLocalNetworkError(_ error: NWError) -> Bool {
        switch error {
        case .dns(let dnsError):
            // Any non-zero DNSServiceErrorType (e.g. -65555 NoAuth, -65570 PolicyDenied)
            // originates from Bonjour service registration, not from the raw TCP socket.
            return dnsError != 0
        case .posix(let code):
            return code == .EPERM || code == .EACCES
        default:
            return false
        }
    }

    public static func isAddressInUseError(_ error: NWError) -> Bool {
        if case .posix(let code) = error {
            return code == .EADDRINUSE
        }
        return false
    }

    public init(port: UInt16 = StreamServer.defaultPort) {
        self.port = port
    }

    deinit {
        pathMonitor?.cancel()
        pathMonitor = nil
        stop()
    }

    public func startNetworkMonitor() {
        pathMonitorQueue.async { [weak self] in
            guard let self, self.pathMonitor == nil else { return }
            let monitor = NWPathMonitor()
            self.lastObservedIP = Self.currentWiFiIPv4()
            monitor.pathUpdateHandler = { [weak self] _ in
                guard let self else { return }
                let ip = Self.currentWiFiIPv4()
                if ip != self.lastObservedIP {
                    self.lastObservedIP = ip
                    self.onNetworkIPChange?(ip)
                }
            }
            monitor.start(queue: self.pathMonitorQueue)
            self.pathMonitor = monitor
        }
    }

    public func stopNetworkMonitor() {
        pathMonitorQueue.async { [weak self] in
            guard let self else { return }
            self.pathMonitor?.cancel()
            self.pathMonitor = nil
            self.lastObservedIP = nil
        }
    }

    public func start(serviceName: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.cleanupConnectionForRestartLocked()
            self.isServerDesiredRunning = true
            self.addressInUseRetries = 0
            self.listenerGeneration &+= 1
            let generation = self.listenerGeneration
            self.cancelActiveListenerAndRunLocked(generation: generation, delayMs: 0) { [weak self] in
                self?.openListenerLocked(serviceName: serviceName, enableBonjour: true, generation: generation)
            }
        }
    }

    private func cleanupConnectionForRestartLocked() {
        stopHeartbeatTimerLocked()
        statsTimer?.cancel()
        statsTimer = nil
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        if let connection = activeConnection {
            activeConnection = nil
            connection.cancel()
        }
        frameDecoder.reset()
        pendingSendBytes = 0
        waitingForKeyframe = false
    }

    /// Cancels any existing `NWListener` and waits for its `.cancelled` transition
    /// (plus a short kernel socket-release settle delay) before invoking `action`.
    /// Prevents `POSIX EADDRINUSE (48)` when restarting or falling back from Bonjour.
    private func cancelActiveListenerAndRunLocked(
        generation: UInt64,
        delayMs: Int,
        action: @escaping () -> Void
    ) {
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        let scheduleAction: (Int) -> Void = { [weak self] waitMs in
            guard let self else { return }
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.isServerDesiredRunning, self.listenerGeneration == generation else { return }
                self.pendingRestartWorkItem = nil
                action()
            }
            self.pendingRestartWorkItem = item
            if waitMs <= 0 {
                self.queue.async(execute: item)
            } else {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(waitMs), execute: item)
            }
        }

        guard let existingListener = listener else {
            scheduleAction(delayMs)
            return
        }

        listener = nil
        let settleMs = max(80, delayMs)
        var resumed = false

        let triggerOnce: (Int) -> Void = { waitMs in
            guard !resumed else { return }
            resumed = true
            scheduleAction(waitMs)
        }

        existingListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            guard self.isServerDesiredRunning, self.listenerGeneration == generation else { return }
            if case .cancelled = state {
                triggerOnce(settleMs)
            }
        }
        existingListener.newConnectionHandler = nil
        existingListener.cancel()

        // Safety fallback in case `existingListener` was already terminal and does not emit `.cancelled`.
        let fallbackItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.isServerDesiredRunning, self.listenerGeneration == generation else { return }
            triggerOnce(0)
        }
        pendingRestartWorkItem = fallbackItem
        queue.asyncAfter(deadline: .now() + .milliseconds(settleMs + 250), execute: fallbackItem)
    }

    private func openListenerLocked(serviceName: String, enableBonjour: Bool, generation: UInt64) {
        guard isServerDesiredRunning, listenerGeneration == generation else { return }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onBonjourStateChange?(false)
            onStateChange?(.failed("Cổng mạng không hợp lệ: \(port)"))
            return
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 5
        tcpOptions.keepaliveInterval = 2
        tcpOptions.keepaliveCount = 3

        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false

        do {
            let listener = try NWListener(using: parameters, on: nwPort)
            if enableBonjour {
                listener.service = NWListener.Service(name: serviceName, type: Self.bonjourServiceType)
            }

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                guard self.isServerDesiredRunning, self.listenerGeneration == generation else { return }

                switch state {
                case .ready:
                    self.addressInUseRetries = 0
                    self.onBonjourStateChange?(enableBonjour)
                    if self.activeConnection == nil {
                        self.onStateChange?(.waiting(port: self.port))
                    }
                case .waiting(let error):
                    if enableBonjour && Self.isBonjourOrLocalNetworkError(error) {
                        self.addressInUseRetries = 0
                        self.listenerGeneration &+= 1
                        let nextGen = self.listenerGeneration
                        self.cancelActiveListenerAndRunLocked(generation: nextGen, delayMs: 80) { [weak self] in
                            self?.openListenerLocked(serviceName: serviceName, enableBonjour: false, generation: nextGen)
                        }
                    } else if Self.isAddressInUseError(error), self.addressInUseRetries < Self.maxAddressInUseRetries {
                        self.addressInUseRetries += 1
                        self.listenerGeneration &+= 1
                        let nextGen = self.listenerGeneration
                        let retryDelay = 200 * self.addressInUseRetries
                        self.cancelActiveListenerAndRunLocked(generation: nextGen, delayMs: retryDelay) { [weak self] in
                            self?.openListenerLocked(serviceName: serviceName, enableBonjour: enableBonjour, generation: nextGen)
                        }
                    }
                case .failed(let error):
                    if enableBonjour && Self.isBonjourOrLocalNetworkError(error) {
                        self.addressInUseRetries = 0
                        self.listenerGeneration &+= 1
                        let nextGen = self.listenerGeneration
                        self.cancelActiveListenerAndRunLocked(generation: nextGen, delayMs: 80) { [weak self] in
                            self?.openListenerLocked(serviceName: serviceName, enableBonjour: false, generation: nextGen)
                        }
                    } else if Self.isAddressInUseError(error), self.addressInUseRetries < Self.maxAddressInUseRetries {
                        self.addressInUseRetries += 1
                        self.listenerGeneration &+= 1
                        let nextGen = self.listenerGeneration
                        let retryDelay = 200 * self.addressInUseRetries
                        self.cancelActiveListenerAndRunLocked(generation: nextGen, delayMs: retryDelay) { [weak self] in
                            self?.openListenerLocked(serviceName: serviceName, enableBonjour: enableBonjour, generation: nextGen)
                        }
                    } else {
                        self.onBonjourStateChange?(false)
                        self.onStateChange?(.failed("Lỗi server TCP: \(error.localizedDescription)"))
                    }
                case .cancelled:
                    self.onBonjourStateChange?(false)
                    self.onStateChange?(.stopped)
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnectionLocked(connection)
            }

            self.listener = listener
            listener.start(queue: queue)
            startStatsTimerLocked()
            onBonjourStateChange?(enableBonjour)
            onStateChange?(.waiting(port: port))
        } catch {
            if enableBonjour {
                listenerGeneration &+= 1
                let nextGen = listenerGeneration
                cancelActiveListenerAndRunLocked(generation: nextGen, delayMs: 80) { [weak self] in
                    self?.openListenerLocked(serviceName: serviceName, enableBonjour: false, generation: nextGen)
                }
            } else {
                onBonjourStateChange?(false)
                onStateChange?(.failed("Không thể mở cổng \(port): \(error.localizedDescription)"))
            }
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    public func sendVideoFrame(_ frame: EncodedVideoFrame) {
        queue.async { [weak self] in
            guard let self, self.activeConnection != nil else { return }

            if !frame.isKeyframe {
                if self.waitingForKeyframe || self.pendingSendBytes > Self.maxPendingBytes {
                    self.totalDroppedFrames += 1
                    self.waitingForKeyframe = true
                    self.triggerKeyframeRequestLocked()
                    return
                }
            } else {
                if self.pendingSendBytes > Self.hardDropPendingBytes {
                    self.totalDroppedFrames += 1
                    self.waitingForKeyframe = true
                    return
                }
                self.waitingForKeyframe = false
            }

            var flags: UInt8 = 0
            if frame.isKeyframe { flags |= PacketHeader.flagKeyframe }
            if frame.hasConfig { flags |= PacketHeader.flagConfig }

            self.sendPacketLocked(
                kind: .video,
                codec: .h264AnnexB,
                flags: flags,
                ptsUs: frame.ptsUs,
                payload: frame.data,
                countsAsVideoFrame: true
            )
        }
    }

    public func sendAudioChunk(_ pcmData: Data, ptsUs: UInt64) {
        queue.async { [weak self] in
            guard let self, self.activeConnection != nil else { return }
            guard self.pendingSendBytes <= Self.hardDropPendingBytes else { return }

            self.sendPacketLocked(
                kind: .audio,
                codec: .pcmS16Le,
                flags: 0,
                ptsUs: ptsUs,
                payload: pcmData,
                countsAsAudioPacket: true
            )
        }
    }

    public func sendControl(_ message: ControlMessage) {
        queue.async { [weak self] in
            guard let self, self.activeConnection != nil else { return }
            self.sendControlLocked(message)
        }
    }

    /// Returns the active Wi-Fi LAN IPv4 address (`en0`), if available.
    public static func currentWiFiIPv4() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return nil
        }
        defer { freeifaddrs(ifaddrPointer) }

        var fallbackIP: String?
        var current: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let interface = current?.pointee {
            defer { current = interface.ifa_next }

            let flags = Int32(truncatingIfNeeded: interface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: interface.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            guard !ip.isEmpty, ip != "127.0.0.1" else { continue }

            if name == "en0" {
                return ip
            }
            if fallbackIP == nil && !name.hasPrefix("pdp_ip") && !name.hasPrefix("utun") {
                fallbackIP = ip
            }
        }

        return fallbackIP
    }

    private func handleNewConnectionLocked(_ connection: NWConnection) {
        if let existing = activeConnection {
            existing.cancel()
            activeConnection = nil
        }

        frameDecoder.reset()
        pendingSendBytes = 0
        waitingForKeyframe = true
        sequence = 0
        activeConnection = connection

        let endpointDescription = Self.describeEndpoint(connection.endpoint)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            guard self.activeConnection === connection else { return }

            switch state {
            case .ready:
                self.onStateChange?(.connected(endpoint: endpointDescription))
                if let hello = self.helloProvider?() {
                    self.sendControlLocked(.hello(hello))
                }
                self.triggerKeyframeRequestLocked(force: true)
                self.startHeartbeatTimerLocked()
                self.receiveNextLocked(on: connection)
            case .failed, .cancelled:
                self.cleanupConnectionLocked(connection)
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func cleanupConnectionLocked(_ connection: NWConnection) {
        guard activeConnection === connection else { return }
        activeConnection = nil
        frameDecoder.reset()
        pendingSendBytes = 0
        waitingForKeyframe = false
        stopHeartbeatTimerLocked()

        if listener != nil {
            onStateChange?(.waiting(port: port))
        } else {
            onStateChange?(.stopped)
        }
    }

    private func receiveNextLocked(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak connection] content, _, isComplete, error in
            guard let self, let connection, self.activeConnection === connection else { return }

            if let content, !content.isEmpty {
                self.parseReceivedDataLocked(content, on: connection)
            }

            guard self.activeConnection === connection else { return }

            if isComplete || error != nil {
                connection.cancel()
                self.cleanupConnectionLocked(connection)
                return
            }

            self.receiveNextLocked(on: connection)
        }
    }

    private func parseReceivedDataLocked(_ data: Data, on connection: NWConnection) {
        let frames: [DecodedFrame]
        do {
            frames = try frameDecoder.append(data)
        } catch {
            // Invalid framing — drop connection to avoid desync loops.
            connection.cancel()
            cleanupConnectionLocked(connection)
            return
        }

        for frame in frames {
            switch frame.header.kind {
            case .control:
                if frame.header.codec == .jsonUtf8,
                   let message = try? ControlMessage.decodeJSON(from: frame.payload) {
                    onControlMessage?(message)
                }
            case .heartbeat:
                // Echo back heartbeat so client can measure RTT if desired.
                sendPacketLocked(
                    kind: .heartbeat,
                    codec: .none,
                    flags: 0,
                    ptsUs: frame.header.ptsUs,
                    payload: Data()
                )
            default:
                break
            }
        }
    }

    private func sendControlLocked(_ message: ControlMessage) {
        guard let payload = try? message.encodeJSON() else { return }
        sendPacketLocked(
            kind: .control,
            codec: .jsonUtf8,
            flags: 0,
            ptsUs: 0,
            payload: payload
        )
    }

    private func sendPacketLocked(
        kind: StreamKind,
        codec: Codec,
        flags: UInt8,
        ptsUs: UInt64,
        payload: Data,
        countsAsVideoFrame: Bool = false,
        countsAsAudioPacket: Bool = false
    ) {
        guard let connection = activeConnection else { return }

        let currentSeq = sequence
        sequence &+= 1

        let header = PacketHeader(
            kind: kind,
            codec: codec,
            flags: flags,
            sequence: currentSeq,
            ptsUs: ptsUs,
            payloadLen: UInt32(payload.count)
        )

        guard let headerBytes = try? header.encode() else { return }

        var packet = Data(capacity: headerBytes.count + payload.count)
        packet.append(headerBytes)
        if !payload.isEmpty {
            packet.append(payload)
        }

        let packetLength = packet.count
        pendingSendBytes += packetLength
        windowBytesSent += packetLength
        if countsAsVideoFrame {
            windowFramesSent += 1
            totalVideoFrames += 1
        }
        if countsAsAudioPacket {
            totalAudioPackets += 1
        }

        connection.send(content: packet, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection else { return }
            guard self.activeConnection === connection else { return }
            self.pendingSendBytes = max(0, self.pendingSendBytes - packetLength)
            if error != nil {
                connection.cancel()
                self.cleanupConnectionLocked(connection)
            }
        })
    }

    private func triggerKeyframeRequestLocked(force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        if force || (now - lastKeyframeRequestTime) >= 0.4 {
            lastKeyframeRequestTime = now
            onKeyframeNeeded?()
        }
    }

    private func startHeartbeatTimerLocked() {
        stopHeartbeatTimerLocked()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self, self.activeConnection != nil else { return }
            let ptsUs = UInt64(max(0, CFAbsoluteTimeGetCurrent() * 1_000_000))
            self.sendPacketLocked(kind: .heartbeat, codec: .none, flags: 0, ptsUs: ptsUs, payload: Data())
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func stopHeartbeatTimerLocked() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    private func startStatsTimerLocked() {
        statsTimer?.cancel()
        windowStartTime = CFAbsoluteTimeGetCurrent()
        windowBytesSent = 0
        windowFramesSent = 0

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = max(0.001, now - self.windowStartTime)
            let fps = Double(self.windowFramesSent) / elapsed
            let bitrateBps = Int((Double(self.windowBytesSent) * 8.0) / elapsed)

            self.windowStartTime = now
            self.windowBytesSent = 0
            self.windowFramesSent = 0

            let telemetry = ServerTelemetry(
                fps: fps,
                bitrateBps: bitrateBps,
                sentVideoFrames: self.totalVideoFrames,
                sentAudioPackets: self.totalAudioPackets,
                droppedFrames: self.totalDroppedFrames
            )
            self.onTelemetry?(telemetry)
        }
        timer.resume()
        statsTimer = timer
    }

    private func stopLocked(notifyStopped: Bool = true) {
        isServerDesiredRunning = false
        listenerGeneration &+= 1
        addressInUseRetries = 0
        cleanupConnectionForRestartLocked()

        if let existingListener = listener {
            listener = nil
            existingListener.stateUpdateHandler = nil
            existingListener.newConnectionHandler = nil
            existingListener.cancel()
        }
        onBonjourStateChange?(false)
        if notifyStopped {
            onStateChange?(.stopped)
        }
    }

    private static func describeEndpoint(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        case .service(let name, _, _, _):
            return name
        default:
            return endpoint.debugDescription
        }
    }
}
