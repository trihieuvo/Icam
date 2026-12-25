import Foundation
import AVFoundation
import SwiftUI
import UIKit

private final class HelloSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: HelloPayload

    init(_ initial: HelloPayload) {
        self.snapshot = initial
    }

    func update(_ value: HelloPayload) {
        lock.lock()
        snapshot = value
        lock.unlock()
    }

    func get() -> HelloPayload {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }
}

@MainActor
public final class IcamViewModel: ObservableObject {
    public let captureManager = CaptureManager()
    private let encoder = H264HardwareEncoder()
    private let server = StreamServer(port: StreamServer.defaultPort)
    private let helloBox: HelloSnapshotBox

    @Published public var availableLenses: [CameraLens] = [.wide, .front]
    @Published public var activeLens: CameraLens = .wide
    @Published public var activePreset: VideoPreset = .p1080_30
    @Published public var bitrateBps: Int = VideoPreset.p1080_30.defaultBitrateBps
    @Published public var audioEnabled: Bool = true
    @Published public var audioMode: AudioMode = .raw
    @Published public var orientation: StreamOrientation = .landscapeRight
    @Published public var mirrorFrontCamera: Bool = false
    @Published public var focusExposureLocked: Bool = false
    @Published public var dimScreenEnabled: Bool = false

    @Published public var isServerRunning: Bool = false
    @Published public var captureStatus: CaptureStatus = .idle
    @Published public var connectionState: ServerConnectionState = .stopped
    @Published public var wifiIPAddress: String = "—"
    @Published public var telemetry: ServerTelemetry = ServerTelemetry()
    @Published public var isSettingsPresented: Bool = false
    @Published public var lastErrorMessage: String?
    @Published public var didCopyAddress: Bool = false

    private var previousBrightness: CGFloat?

    public var port: UInt16 { server.port }
    public var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    public var captureSession: AVCaptureSession {
        captureManager.session
    }

    public init() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let discovered = CaptureManager.discoverAvailableLenses()
        let initialLenses = discovered.isEmpty ? [.wide, .front] : discovered
        let initialLens: CameraLens = initialLenses.contains(.wide) ? .wide : initialLenses[0]

        self.availableLenses = initialLenses
        self.activeLens = initialLens
        self.helloBox = HelloSnapshotBox(
            HelloPayload(
                deviceName: UIDevice.current.name,
                protocolVersion: PacketHeader.protocolVersion,
                appVersion: version,
                availableLenses: initialLenses,
                activeLens: initialLens,
                preset: .p1080_30,
                bitrateBps: VideoPreset.p1080_30.defaultBitrateBps,
                audioEnabled: true,
                audioMode: .raw,
                audioSampleRate: 48_000,
                audioChannels: 1,
                orientation: .landscapeRight
            )
        )

        wirePipelines()
        refreshNetworkInfo()
    }

    public func onAppear() {
        refreshNetworkInfo()
        startCapturePreviewIfNeeded()
        if !isServerRunning {
            startServer()
        }
    }

    public func onDisappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        restoreBrightnessIfNeeded()
    }

    public func refreshNetworkInfo() {
        wifiIPAddress = StreamServer.currentWiFiIPv4() ?? "Chưa có Wi-Fi"
    }

    public func toggleServer() {
        if isServerRunning {
            stopServer()
        } else {
            startServer()
        }
    }

    public func startServer() {
        refreshNetworkInfo()
        lastErrorMessage = nil
        syncHelloSnapshot()
        configureEncoderForCurrentPreset()
        captureManager.resetTimeline()
        startCapturePreviewIfNeeded()

        let deviceName = UIDevice.current.name
        server.start(serviceName: deviceName)
        isServerRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
    }

    public func stopServer() {
        server.stop()
        encoder.stop()
        isServerRunning = false
        connectionState = .stopped
        telemetry = ServerTelemetry()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    public func selectLens(_ lens: CameraLens) {
        guard availableLenses.contains(lens) else { return }
        activeLens = lens
        syncHelloSnapshot()
        captureManager.switchLens(lens)
        encoder.requestKeyframe()
        sendStatusUpdate()
    }

    public func selectPreset(_ preset: VideoPreset) {
        activePreset = preset
        bitrateBps = preset.defaultBitrateBps
        syncHelloSnapshot()
        captureManager.setPreset(preset)
        if isServerRunning {
            configureEncoderForCurrentPreset()
        }
        sendStatusUpdate()
    }

    public func updateBitrate(mbps: Double) {
        let clamped = max(1.0, min(20.0, mbps))
        bitrateBps = Int((clamped * 1_000_000.0).rounded())
        syncHelloSnapshot()
        encoder.updateBitrate(bitrateBps)
        sendStatusUpdate()
    }

    public func toggleAudio() {
        setAudioEnabled(!audioEnabled)
    }

    public func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        syncHelloSnapshot()
        captureManager.setAudio(enabled: audioEnabled, mode: audioMode)
        sendStatusUpdate()
    }

    public func setAudioMode(_ mode: AudioMode) {
        audioMode = mode
        syncHelloSnapshot()
        captureManager.setAudio(enabled: audioEnabled, mode: audioMode)
        sendStatusUpdate()
    }

    public func setOrientation(_ orientation: StreamOrientation) {
        self.orientation = orientation
        syncHelloSnapshot()
        captureManager.setOrientation(orientation)
        if isServerRunning {
            configureEncoderForCurrentPreset()
        }
        sendStatusUpdate()
    }

    public func setMirrorFront(_ mirror: Bool) {
        mirrorFrontCamera = mirror
        captureManager.setMirrorFront(mirror)
        sendStatusUpdate()
    }

    public func setFocusExposureLocked(_ locked: Bool) {
        focusExposureLocked = locked
        captureManager.setFocusExposureLocked(locked)
        sendStatusUpdate()
    }

    public func toggleDimScreen() {
        setDimScreen(!dimScreenEnabled)
    }

    public func setDimScreen(_ enabled: Bool) {
        guard dimScreenEnabled != enabled else { return }
        dimScreenEnabled = enabled
        if enabled {
            if let screen = activeWindowScene()?.screen {
                previousBrightness = screen.brightness
                screen.brightness = 0.01
            }
        } else {
            restoreBrightnessIfNeeded()
        }
        sendStatusUpdate()
    }

    public func requestKeyframe() {
        encoder.requestKeyframe()
    }

    public func copyAddressToPasteboard() {
        guard let ip = StreamServer.currentWiFiIPv4() else { return }
        wifiIPAddress = ip
        UIPasteboard.general.string = "\(ip):\(port)"
        didCopyAddress = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.didCopyAddress = false
        }
    }

    public func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func startCapturePreviewIfNeeded() {
        if case .running = captureStatus { return }
        captureManager.prepareAndStart(
            lens: activeLens,
            preset: activePreset,
            audioEnabled: audioEnabled,
            audioMode: audioMode,
            orientation: orientation,
            mirrorFront: mirrorFrontCamera,
            focusExposureLocked: focusExposureLocked
        )
    }

    private func configureEncoderForCurrentPreset() {
        let width = orientation.isPortrait ? activePreset.height : activePreset.width
        let height = orientation.isPortrait ? activePreset.width : activePreset.height
        encoder.configure(
            width: width,
            height: height,
            fps: activePreset.fps,
            bitrateBps: bitrateBps
        )
    }

    private func syncHelloSnapshot() {
        helloBox.update(
            HelloPayload(
                deviceName: UIDevice.current.name,
                protocolVersion: PacketHeader.protocolVersion,
                appVersion: appVersion,
                availableLenses: availableLenses,
                activeLens: activeLens,
                preset: activePreset,
                bitrateBps: bitrateBps,
                audioEnabled: audioEnabled,
                audioMode: audioMode,
                audioSampleRate: 48_000,
                audioChannels: 1,
                orientation: orientation
            )
        )
    }

    private func wirePipelines() {
        let encoder = self.encoder
        let server = self.server
        let helloBox = self.helloBox

        captureManager.onVideoFrame = { sampleBuffer, ptsUs in
            encoder.encode(sampleBuffer: sampleBuffer, ptsUs: ptsUs)
        }

        captureManager.onAudioChunk = { pcmData, ptsUs in
            server.sendAudioChunk(pcmData, ptsUs: ptsUs)
        }

        captureManager.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.captureStatus = status
                if case .failed(let message) = status {
                    self.lastErrorMessage = message
                }
            }
        }

        captureManager.onAvailableLensesChange = { [weak self] lenses in
            Task { @MainActor [weak self] in
                guard let self, !lenses.isEmpty else { return }
                self.availableLenses = lenses
                if !lenses.contains(self.activeLens) {
                    self.activeLens = lenses.contains(.wide) ? .wide : lenses[0]
                }
                self.syncHelloSnapshot()
            }
        }

        encoder.onEncodedFrame = { frame in
            server.sendVideoFrame(frame)
        }

        encoder.onError = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.lastErrorMessage = "Lỗi encoder H.264: \(error.localizedDescription)"
            }
        }

        server.helloProvider = {
            helloBox.get()
        }

        server.onControlMessage = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleControlMessage(message)
            }
        }

        server.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connectionState = state
                if case .connected = state {
                    self.refreshNetworkInfo()
                    self.sendStatusUpdate()
                }
                if case .failed(let message) = state {
                    self.lastErrorMessage = message
                }
            }
        }

        server.onTelemetry = { [weak self] stats in
            Task { @MainActor [weak self] in
                self?.telemetry = stats
            }
        }

        server.onKeyframeNeeded = {
            encoder.requestKeyframe()
        }
    }

    private func handleControlMessage(_ message: ControlMessage) {
        switch message {
        case .setCamera(let payload):
            if let lens = payload.lens {
                selectLens(lens)
            }
            if let locked = payload.focusExposureLocked {
                setFocusExposureLocked(locked)
            }
            if let mirror = payload.mirrorFront {
                setMirrorFront(mirror)
            }
            if let orientation = payload.orientation {
                setOrientation(orientation)
            }
        case .setVideo(let payload):
            if let preset = payload.preset {
                selectPreset(preset)
            }
            if let bitrate = payload.bitrateBps {
                bitrateBps = max(500_000, min(20_000_000, bitrate))
                syncHelloSnapshot()
                encoder.updateBitrate(bitrateBps)
                sendStatusUpdate()
            }
        case .setAudio(let payload):
            let newEnabled = payload.enabled ?? audioEnabled
            let newMode = payload.mode ?? audioMode
            audioEnabled = newEnabled
            audioMode = newMode
            syncHelloSnapshot()
            captureManager.setAudio(enabled: newEnabled, mode: newMode)
            sendStatusUpdate()
        case .setDimScreen(let payload):
            setDimScreen(payload.enabled)
        case .requestKeyframe:
            requestKeyframe()
        case .hello, .status:
            break
        }
    }

    private func sendStatusUpdate() {
        guard isConnected else { return }
        let status = StatusPayload(
            activeLens: activeLens,
            preset: activePreset,
            fps: telemetry.fps,
            bitrateBps: bitrateBps,
            audioEnabled: audioEnabled,
            audioMode: audioMode,
            dimScreen: dimScreenEnabled,
            focusExposureLocked: focusExposureLocked,
            orientation: orientation,
            droppedFrames: telemetry.droppedFrames
        )
        server.sendControl(.status(status))
    }

    private func restoreBrightnessIfNeeded() {
        guard let previous = previousBrightness else { return }
        previousBrightness = nil
        activeWindowScene()?.screen.brightness = previous
    }

    private func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}
