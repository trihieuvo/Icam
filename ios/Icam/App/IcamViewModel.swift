import Foundation
import AVFoundation
import Combine
import SwiftUI
import UIKit

public struct FocusIndicatorState: Equatable, Sendable {
    public let id: UUID
    public let point: CGPoint

    public init(id: UUID = UUID(), point: CGPoint) {
        self.id = id
        self.point = point
    }
}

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
    private let preferences: UserPreferences
    private let helloBox: HelloSnapshotBox
    private var cancellables = Set<AnyCancellable>()
    private var statusTimerTask: Task<Void, Never>?
    private var focusFadeTask: Task<Void, Never>?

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
    @Published public var isBonjourActive: Bool = false
    @Published public var captureStatus: CaptureStatus = .idle
    @Published public var connectionState: ServerConnectionState = .stopped
    @Published public var wifiIPAddress: String = "—"
    @Published public var telemetry: ServerTelemetry = ServerTelemetry()
    @Published public var isSettingsPresented: Bool = false
    @Published public var lastErrorMessage: String?
    @Published public var didCopyAddress: Bool = false
    @Published public var zoomFactor: CGFloat = 1.0
    @Published public var focusIndicator: FocusIndicatorState?
    @Published public var audioPeakLevel: Float = 0.0
    @Published public var batteryPercent: Int?
    @Published public var thermalState: ProcessInfo.ThermalState = .nominal

    private var previousBrightness: CGFloat?

    public var thermalStateName: String {
        Self.thermalStateName(for: thermalState)
    }

    public var isThermalWarning: Bool {
        thermalState == .serious || thermalState == .critical
    }

    public var port: UInt16 { server.port }
    public var portText: String { String(server.port) }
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

    public init(preferences: UserPreferences = UserPreferences()) {
        self.preferences = preferences
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let discovered = CaptureManager.discoverAvailableLenses()
        let initialLenses = discovered.isEmpty ? [.wide, .front] : discovered
        let savedLens = preferences.activeLens
        let initialLens: CameraLens = initialLenses.contains(savedLens)
            ? savedLens
            : (initialLenses.contains(.wide) ? .wide : initialLenses[0])
        let savedPreset = preferences.activePreset
        let savedBitrate = preferences.bitrateBps
        let savedAudioEnabled = preferences.audioEnabled
        let savedAudioMode = preferences.audioMode
        let savedOrientation = preferences.orientation
        let savedMirrorFront = preferences.mirrorFrontCamera

        self.availableLenses = initialLenses
        self.activeLens = initialLens
        self.activePreset = savedPreset
        self.bitrateBps = savedBitrate
        self.audioEnabled = savedAudioEnabled
        self.audioMode = savedAudioMode
        self.orientation = savedOrientation
        self.mirrorFrontCamera = savedMirrorFront
        self.helloBox = HelloSnapshotBox(
            HelloPayload(
                deviceName: UIDevice.current.name,
                protocolVersion: PacketHeader.protocolVersion,
                appVersion: version,
                availableLenses: initialLenses,
                activeLens: initialLens,
                preset: savedPreset,
                bitrateBps: savedBitrate,
                audioEnabled: savedAudioEnabled,
                audioMode: savedAudioMode,
                audioSampleRate: 48_000,
                audioChannels: 1,
                orientation: savedOrientation
            )
        )

        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshDeviceHealth()
        wirePipelines()
        observeSystemHealth()
        refreshNetworkInfo()
        server.startNetworkMonitor()
    }

    public func onAppear() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshNetworkInfo()
        refreshDeviceHealth()
        server.startNetworkMonitor()
        startCapturePreviewIfNeeded()
        if !isServerRunning {
            startServer()
        } else {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    public func onDisappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        restoreBrightnessIfNeeded()
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshNetworkInfo()
            refreshDeviceHealth()
            if isServerRunning {
                UIApplication.shared.isIdleTimerDisabled = true
                configureEncoderForCurrentPreset()
                encoder.requestKeyframe()
            }
        case .background:
            // Avoid calling hardware VideoToolbox while backgrounded (causes OSStatus -12903/-12912).
            encoder.stop()
        default:
            break
        }
    }

    public func refreshNetworkInfo() {
        wifiIPAddress = StreamServer.currentWiFiIPv4() ?? "Chưa có Wi-Fi"
    }

    public func refreshDeviceHealth() {
        batteryPercent = Self.readBatteryPercent()
        thermalState = ProcessInfo.processInfo.thermalState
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
        stopPeriodicStatusUpdates()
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
        preferences.activeLens = lens
        zoomFactor = 1.0
        focusIndicator = nil
        syncHelloSnapshot()
        captureManager.switchLens(lens)
        encoder.requestKeyframe()
        sendStatusUpdate()
    }

    public func selectPreset(_ preset: VideoPreset) {
        activePreset = preset
        bitrateBps = preset.defaultBitrateBps
        preferences.activePreset = preset
        preferences.bitrateBps = bitrateBps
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
        preferences.bitrateBps = bitrateBps
        syncHelloSnapshot()
        encoder.updateBitrate(bitrateBps)
        sendStatusUpdate()
    }

    public func toggleAudio() {
        setAudioEnabled(!audioEnabled)
    }

    public func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        preferences.audioEnabled = enabled
        if !enabled {
            audioPeakLevel = 0.0
        }
        syncHelloSnapshot()
        captureManager.setAudio(enabled: audioEnabled, mode: audioMode)
        sendStatusUpdate()
    }

    public func setAudioMode(_ mode: AudioMode) {
        audioMode = mode
        preferences.audioMode = mode
        syncHelloSnapshot()
        captureManager.setAudio(enabled: audioEnabled, mode: audioMode)
        sendStatusUpdate()
    }

    public func setOrientation(_ orientation: StreamOrientation) {
        self.orientation = orientation
        preferences.orientation = orientation
        syncHelloSnapshot()
        captureManager.setOrientation(orientation)
        if isServerRunning {
            configureEncoderForCurrentPreset()
        }
        sendStatusUpdate()
    }

    public func setMirrorFront(_ mirror: Bool) {
        mirrorFrontCamera = mirror
        preferences.mirrorFrontCamera = mirror
        captureManager.setMirrorFront(mirror)
        sendStatusUpdate()
    }

    public func setFocusExposureLocked(_ locked: Bool) {
        focusExposureLocked = locked
        captureManager.setFocusExposureLocked(locked)
        sendStatusUpdate()
    }

    public func focusAndExpose(layerPoint: CGPoint, devicePoint: CGPoint) {
        guard !dimScreenEnabled else { return }
        focusFadeTask?.cancel()
        focusIndicator = FocusIndicatorState(point: layerPoint)
        captureManager.focusAndExpose(at: devicePoint)
        focusFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.focusIndicator = nil
        }
    }

    public func setZoomFactor(_ factor: CGFloat) {
        captureManager.setZoomFactor(factor)
    }

    public func resetZoom() {
        captureManager.setZoomFactor(1.0)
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

        captureManager.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.audioEnabled else { return }
                self.audioPeakLevel = level
            }
        }

        captureManager.onAudioError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.lastErrorMessage = message
            }
        }

        captureManager.onZoomFactorChange = { [weak self] factor in
            Task { @MainActor [weak self] in
                self?.zoomFactor = factor
            }
        }

        captureManager.onFocusExposureLockChange = { [weak self] locked in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.focusExposureLocked != locked {
                    self.focusExposureLocked = locked
                    self.sendStatusUpdate()
                }
            }
        }

        captureManager.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.captureStatus = status
                if case .running = status {
                    // Keep active audio level meter live.
                } else {
                    self.audioPeakLevel = 0.0
                }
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
                switch state {
                case .connected:
                    self.lastErrorMessage = nil
                    self.refreshNetworkInfo()
                    self.refreshDeviceHealth()
                    self.sendStatusUpdate()
                    self.startPeriodicStatusUpdates()
                case .waiting:
                    if let message = self.lastErrorMessage, message.hasPrefix("Lỗi server TCP:") {
                        self.lastErrorMessage = nil
                    }
                    self.stopPeriodicStatusUpdates()
                case .failed(let message):
                    self.lastErrorMessage = message
                    self.stopPeriodicStatusUpdates()
                case .stopped:
                    self.stopPeriodicStatusUpdates()
                }
            }
        }

        server.onBonjourStateChange = { [weak self] active in
            Task { @MainActor [weak self] in
                self?.isBonjourActive = active
            }
        }

        server.onNetworkIPChange = { [weak self] ip in
            Task { @MainActor [weak self] in
                self?.wifiIPAddress = ip ?? "Chưa có Wi-Fi"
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
                bitrateBps = max(UserPreferences.minBitrateBps, min(UserPreferences.maxBitrateBps, bitrate))
                preferences.bitrateBps = bitrateBps
                syncHelloSnapshot()
                encoder.updateBitrate(bitrateBps)
                sendStatusUpdate()
            }
        case .setAudio(let payload):
            let newEnabled = payload.enabled ?? audioEnabled
            let newMode = payload.mode ?? audioMode
            audioEnabled = newEnabled
            audioMode = newMode
            preferences.audioEnabled = newEnabled
            preferences.audioMode = newMode
            if !newEnabled {
                audioPeakLevel = 0.0
            }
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
            droppedFrames: telemetry.droppedFrames,
            batteryPercent: batteryPercent,
            thermalState: thermalStateName
        )
        server.sendControl(.status(status))
    }

    private func observeSystemHealth() {
        NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshDeviceHealth()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshDeviceHealth()
                self.sendStatusUpdate()
            }
            .store(in: &cancellables)
    }

    private func startPeriodicStatusUpdates() {
        stopPeriodicStatusUpdates()
        statusTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, let self, self.isConnected else { break }
                self.refreshDeviceHealth()
                self.sendStatusUpdate()
            }
        }
    }

    private func stopPeriodicStatusUpdates() {
        statusTimerTask?.cancel()
        statusTimerTask = nil
    }

    private static func readBatteryPercent() -> Int? {
        let level = UIDevice.current.batteryLevel
        guard level >= 0.0 && level <= 1.0 else { return nil }
        return Int((level * 100.0).rounded())
    }

    private static func thermalStateName(for state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "nominal"
        }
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
