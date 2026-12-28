import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import UIKit

public enum CaptureStatus: Equatable, Sendable {
    case idle
    case running
    case permissionDenied
    case simulatorFallback
    case failed(String)
}

/// Manages `AVCaptureSession` for multi-lens video and 48kHz mono audio capture,
/// synchronized onto a shared `CMClock` with microsecond presentation timestamps.
public final class CaptureManager: NSObject, @unchecked Sendable {
    public typealias VideoFrameHandler = @Sendable (CMSampleBuffer, UInt64) -> Void
    public typealias AudioChunkHandler = @Sendable (Data, UInt64) -> Void

    public let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "dev.trihieuvo.icam.capture.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "dev.trihieuvo.icam.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "dev.trihieuvo.icam.capture.audio", qos: .userInteractive)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let audioConverter = AudioPcmConverter()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var isSessionConfigured = false
    private var baseClockTime: CMTime = .invalid
    private let clockLock = NSLock()

    private var activeLens: CameraLens = .wide
    private var activePreset: VideoPreset = .p1080_30
    private var activeAudioEnabled: Bool = true
    private var activeAudioMode: AudioMode = .raw
    private var activeOrientation: StreamOrientation = .landscapeRight
    private var mirrorFrontCamera: Bool = false
    private var focusExposureLocked: Bool = false
    private var currentZoomFactor: CGFloat = 1.0
    private var lastAudioLevelReportTime: CFAbsoluteTime = 0
    private var audioRouteObserver: NSObjectProtocol?
    private var audioInterruptionObserver: NSObjectProtocol?
    private var runtimeErrorObserver: NSObjectProtocol?
    private var autoGain = AudioAutoGain() // audioQueue only
    private var audioWatchdog: DispatchSourceTimer? // sessionQueue only
    private var lastAudioSampleUptime: TimeInterval = 0 // guarded by clockLock
    private static let audioStallSeconds: TimeInterval = 3

    public var onVideoFrame: VideoFrameHandler?
    public var onAudioChunk: AudioChunkHandler?
    public var onAudioLevel: (@Sendable (Float) -> Void)?
    public var onAudioError: (@Sendable (String) -> Void)?
    public var onZoomFactorChange: (@Sendable (CGFloat) -> Void)?
    public var onFocusExposureLockChange: (@Sendable (Bool) -> Void)?
    public var onStatusChange: (@Sendable (CaptureStatus) -> Void)?
    public var onAvailableLensesChange: (@Sendable ([CameraLens]) -> Void)?

    public override init() {
        super.init()
        observeAudioSessionNotifications()
        observeSessionRuntimeErrors()
    }

    deinit {
        if let observer = audioRouteObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = audioInterruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = runtimeErrorObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        audioWatchdog?.cancel()
    }

    public static func discoverAvailableLenses() -> [CameraLens] {
        var lenses: [CameraLens] = []
        for lens in CameraLens.allCases {
            if findDevice(for: lens) != nil {
                lenses.append(lens)
            }
        }
        return lenses
    }

    public func prepareAndStart(
        lens: CameraLens,
        preset: VideoPreset,
        audioEnabled: Bool,
        audioMode: AudioMode,
        orientation: StreamOrientation,
        mirrorFront: Bool,
        focusExposureLocked: Bool
    ) {
        activeLens = lens
        activePreset = preset
        activeAudioEnabled = audioEnabled
        activeAudioMode = audioMode
        activeOrientation = orientation
        mirrorFrontCamera = mirrorFront
        self.focusExposureLocked = focusExposureLocked

        Task { [weak self] in
            guard let self else { return }

            let available = Self.discoverAvailableLenses()
            self.onAvailableLensesChange?(available)

            #if targetEnvironment(simulator)
            if available.isEmpty {
                self.onStatusChange?(.simulatorFallback)
                return
            }
            #endif

            let videoGranted = await Self.requestCameraPermission()
            guard videoGranted else {
                self.onStatusChange?(.permissionDenied)
                return
            }

            if audioEnabled {
                await self.ensureMicrophonePermission()
            }

            self.sessionQueue.async { [weak self] in
                self?.configureAndStartLocked(availableLenses: available)
            }
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.stopAudioWatchdogLocked()
            self.resetAudioProcessing()
            self.resetBaseClock()
            self.onStatusChange?(.idle)
        }
    }

    public func switchLens(_ lens: CameraLens) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activeLens = lens
            self.currentZoomFactor = 1.0
            guard self.isSessionConfigured else {
                self.onZoomFactorChange?(1.0)
                return
            }
            self.session.beginConfiguration()
            self.configureVideoInputLocked(lens: lens)
            self.applyPresetAndFrameRateLocked(preset: self.activePreset)
            self.applyVideoConnectionSettingsLocked()
            self.session.commitConfiguration()
            self.applyZoomFactorLocked(1.0, forceNotify: true)
            self.applyFocusExposureLockLocked()
            if self.activeAudioEnabled {
                self.configureAudioSession(mode: self.activeAudioMode)
            }
        }
    }

    public func setPreset(_ preset: VideoPreset) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activePreset = preset
            guard self.isSessionConfigured else { return }
            self.session.beginConfiguration()
            self.applyPresetAndFrameRateLocked(preset: preset)
            self.applyVideoConnectionSettingsLocked()
            self.session.commitConfiguration()
            self.applyZoomFactorLocked(self.currentZoomFactor, forceNotify: false)
            self.applyFocusExposureLockLocked()
        }
    }

    public func setAudio(enabled: Bool, mode: AudioMode) {
        if enabled {
            Task { [weak self] in
                guard let self else { return }
                await self.ensureMicrophonePermission()
                self.applyAudioSettings(enabled: enabled, mode: mode)
            }
        } else {
            applyAudioSettings(enabled: false, mode: mode)
        }
    }

    private func applyAudioSettings(enabled: Bool, mode: AudioMode) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let modeChanged = self.activeAudioMode != mode
            let enabledChanged = self.activeAudioEnabled != enabled
            self.activeAudioEnabled = enabled
            self.activeAudioMode = mode

            guard self.isSessionConfigured else { return }

            if modeChanged || (enabled && enabledChanged) {
                self.configureAudioSession(mode: mode)
            }

            if enabledChanged {
                self.session.beginConfiguration()
                self.configureAudioInputOutputLocked(enabled: enabled)
                self.session.commitConfiguration()
                if enabled {
                    self.markAudioSample()
                } else {
                    self.resetAudioProcessing()
                }
            }
        }
    }

    public func setOrientation(_ orientation: StreamOrientation) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activeOrientation = orientation
            guard self.isSessionConfigured else { return }
            self.applyVideoConnectionSettingsLocked()
        }
    }

    public func setMirrorFront(_ mirror: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.mirrorFrontCamera = mirror
            guard self.isSessionConfigured else { return }
            self.applyVideoConnectionSettingsLocked()
        }
    }

    public func setFocusExposureLocked(_ locked: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.focusExposureLocked = locked
            guard self.isSessionConfigured else { return }
            self.applyFocusExposureLockLocked()
        }
    }

    public func focusAndExpose(at devicePoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let wasLocked = self.focusExposureLocked
            self.focusExposureLocked = false
            if wasLocked {
                self.onFocusExposureLockChange?(false)
            }
            guard let device = self.videoInput?.device else { return }
            let clamped = CGPoint(
                x: max(0.0, min(1.0, devicePoint.x)),
                y: max(0.0, min(1.0, devicePoint.y))
            )
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = clamped
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = clamped
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                } else if device.isExposureModeSupported(.autoExpose) {
                    device.exposureMode = .autoExpose
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
                device.unlockForConfiguration()
            } catch {
                // Non-fatal: device may reject configuration mid-transition.
            }
        }
    }

    public func setZoomFactor(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.applyZoomFactorLocked(factor, forceNotify: false)
        }
    }

    public func resetTimeline() {
        resetBaseClock()
    }

    private func configureAndStartLocked(availableLenses: [CameraLens]) {
        guard !availableLenses.isEmpty else {
            onStatusChange?(.failed("Không tìm thấy camera khả dụng trên thiết bị."))
            return
        }

        if !availableLenses.contains(activeLens), let fallback = availableLenses.first {
            activeLens = fallback
        }

        if activeAudioEnabled {
            configureAudioSession(mode: activeAudioMode)
        }

        session.beginConfiguration()

        if !isSessionConfigured {
            session.automaticallyConfiguresApplicationAudioSession = false

            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }

            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        }

        let inputOk = configureVideoInputLocked(lens: activeLens)
        if !inputOk {
            session.commitConfiguration()
            onStatusChange?(.failed("Không thể mở cảm biến camera đã chọn."))
            return
        }

        applyPresetAndFrameRateLocked(preset: activePreset)
        applyVideoConnectionSettingsLocked()
        configureAudioInputOutputLocked(enabled: activeAudioEnabled)

        session.commitConfiguration()
        isSessionConfigured = true
        applyZoomFactorLocked(1.0, forceNotify: true)
        applyFocusExposureLockLocked()
        resetBaseClock()

        if !session.isRunning {
            session.startRunning()
        }
        startAudioWatchdogLocked()
        onStatusChange?(.running)
    }

    @discardableResult
    private func configureVideoInputLocked(lens: CameraLens) -> Bool {
        guard let device = Self.findDevice(for: lens) ?? Self.findDevice(for: .wide) else {
            return false
        }

        do {
            let newInput = try AVCaptureDeviceInput(device: device)
            if let existing = videoInput {
                session.removeInput(existing)
                videoInput = nil
            }
            if session.canAddInput(newInput) {
                session.addInput(newInput)
                videoInput = newInput
                return true
            }
        } catch {
            onStatusChange?(.failed("Lỗi cấu hình camera: \(error.localizedDescription)"))
        }
        return false
    }

    private func configureAudioInputOutputLocked(enabled: Bool) {
        if enabled {
            if audioInput == nil,
               let mic = AVCaptureDevice.default(for: .audio),
               let newMicInput = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(newMicInput) {
                session.addInput(newMicInput)
                audioInput = newMicInput
            }
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
            }
        } else {
            if let existingInput = audioInput {
                session.removeInput(existingInput)
                audioInput = nil
            }
            if session.outputs.contains(audioOutput) {
                session.removeOutput(audioOutput)
            }
        }
    }

    private func applyPresetAndFrameRateLocked(preset: VideoPreset) {
        guard let device = videoInput?.device else {
            return
        }

        let targetWidth = preset.width
        let targetHeight = preset.height
        let targetFps = Double(preset.fps)

        if let bestFormat = Self.selectBestFormat(for: device, width: targetWidth, height: targetHeight, fps: targetFps) {
            do {
                try device.lockForConfiguration()
                device.activeFormat = bestFormat
                let frameDuration = CMTime(value: 1, timescale: preset.fps)
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
                if device.isLowLightBoostSupported {
                    device.automaticallyEnablesLowLightBoostWhenAvailable = true
                }
                device.unlockForConfiguration()
                return
            } catch {
                // Fall back to session preset below.
            }
        }

        let sessionPreset: AVCaptureSession.Preset = (preset == .p720_30) ? .hd1280x720 : .hd1920x1080
        if session.canSetSessionPreset(sessionPreset) {
            session.sessionPreset = sessionPreset
        }

        do {
            try device.lockForConfiguration()
            let ranges = device.activeFormat.videoSupportedFrameRateRanges
            if ranges.contains(where: { $0.minFrameRate <= targetFps && targetFps <= $0.maxFrameRate }) {
                let frameDuration = CMTime(value: 1, timescale: preset.fps)
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            }
            device.unlockForConfiguration()
        } catch {
            // Keep hardware default frame rate if locking fails.
        }
    }

    private func applyVideoConnectionSettingsLocked() {
        guard let connection = videoOutput.connection(with: .video) else { return }

        let angle = activeOrientation.videoRotationAngle
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }

        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = (activeLens == .front) && mirrorFrontCamera
        }

        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .standard
        }
    }

    private func applyZoomFactorLocked(_ requestedFactor: CGFloat, forceNotify: Bool) {
        guard let device = videoInput?.device else {
            currentZoomFactor = 1.0
            if forceNotify {
                onZoomFactorChange?(1.0)
            }
            return
        }
        let maxAllowed = max(1.0, min(device.activeFormat.videoMaxZoomFactor, 8.0))
        let clamped = max(1.0, min(requestedFactor, maxAllowed))
        let previous = currentZoomFactor
        currentZoomFactor = clamped

        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
            if forceNotify || abs(clamped - previous) > 0.005 || clamped == 1.0 || clamped == maxAllowed {
                onZoomFactorChange?(clamped)
            }
        } catch {
            let actual = device.videoZoomFactor
            currentZoomFactor = actual
            if forceNotify || abs(actual - previous) > 0.005 {
                onZoomFactorChange?(actual)
            }
        }
    }

    private func applyFocusExposureLockLocked() {
        guard let device = videoInput?.device else { return }
        do {
            try device.lockForConfiguration()
            if focusExposureLocked {
                if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }
                if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            } else {
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
        } catch {
            // Non-fatal: device may reject lock mid-transition.
        }
    }

    private func observeAudioSessionNotifications() {
        let center = NotificationCenter.default
        audioRouteObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            // Ignore our own category/data-source updates to avoid re-entrancy loops.
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .override, .wakeFromSleep, .noSuitableRouteForCategory:
                self.sessionQueue.async { [weak self] in
                    guard let self, self.isSessionConfigured, self.activeAudioEnabled else { return }
                    self.configureAudioSession(mode: self.activeAudioMode)
                }
            default:
                break
            }
        }
        audioInterruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if rawType == AVAudioSession.InterruptionType.ended.rawValue {
                self.sessionQueue.async { [weak self] in
                    guard let self, self.isSessionConfigured, self.activeAudioEnabled else { return }
                    self.configureAudioSession(mode: self.activeAudioMode)
                }
            }
        }
    }

    private func ensureMicrophonePermission() async {
        if await !Self.requestMicrophonePermission() {
            onAudioError?("Chưa được cấp quyền Micro. Bật trong Cài đặt > Icam.")
        }
    }

    private func resetAudioProcessing() {
        audioQueue.async { [weak self] in
            self?.audioConverter.reset()
            self?.autoGain.reset()
        }
    }

    private func markAudioSample() {
        clockLock.lock()
        lastAudioSampleUptime = ProcessInfo.processInfo.systemUptime
        clockLock.unlock()
    }

    private func secondsSinceAudioSample() -> TimeInterval {
        clockLock.lock()
        defer { clockLock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastAudioSampleUptime
    }

    /// The mic can stop delivering buffers without any notification; rebuild it when that happens.
    private func startAudioWatchdogLocked() {
        stopAudioWatchdogLocked()
        markAudioSample()
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.activeAudioEnabled,
                  self.session.isRunning,
                  !self.session.isInterrupted,
                  AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  self.secondsSinceAudioSample() > Self.audioStallSeconds else { return }
            self.restartAudioLocked()
        }
        timer.resume()
        audioWatchdog = timer
    }

    private func stopAudioWatchdogLocked() {
        audioWatchdog?.cancel()
        audioWatchdog = nil
    }

    private func restartAudioLocked() {
        markAudioSample() // wait a full period before trying again
        session.beginConfiguration()
        configureAudioInputOutputLocked(enabled: false)
        session.commitConfiguration()
        resetAudioProcessing()
        configureAudioSession(mode: activeAudioMode)
        session.beginConfiguration()
        configureAudioInputOutputLocked(enabled: true)
        session.commitConfiguration()
    }

    private func observeSessionRuntimeErrors() {
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async { [weak self] in
                guard let self, self.isSessionConfigured, self.audioWatchdog != nil else { return }
                if self.activeAudioEnabled {
                    self.configureAudioSession(mode: self.activeAudioMode)
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    private func configureAudioSession(mode: AudioMode) {
        let audioSession = AVAudioSession.sharedInstance()
        // `.videoRecording` preserves full 48kHz bandwidth with proper camera preamp gain
        // and beamforming (unlike `.measurement`, which drops mic gain by ~20 dB and forces
        // the bottom mic right next to the USB cable).
        let sessionMode: AVAudioSession.Mode = (mode == .voiceChat) ? .voiceChat : .videoRecording
        // Omit Bluetooth HFP so paired earbuds cannot hijack the iPhone's built-in mic to 8/16 kHz.
        let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .mixWithOthers]

        do {
            try audioSession.setCategory(.playAndRecord, mode: sessionMode, options: options)
            try audioSession.setPreferredSampleRate(AudioPcmConverter.targetSampleRate)
            try audioSession.setPreferredIOBufferDuration(0.01) // 10ms low-latency buffer
            try audioSession.setActive(true)
            selectPreferredBuiltInMic(on: audioSession)
        } catch {
            onAudioError?("Không mở được micro: \(error.localizedDescription)")
        }
    }

    private func selectPreferredBuiltInMic(on audioSession: AVAudioSession) {
        // Explicitly pin to the iPhone's built-in microphone so USB-C accessories/hosts
        // cannot steal or degrade the capture route.
        if let builtInMic = audioSession.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? audioSession.setPreferredInput(builtInMic)

            let targetOrientation: AVAudioSession.Orientation = (activeLens == .front) ? .front : .back
            if let dataSources = builtInMic.dataSources, !dataSources.isEmpty {
                let preferredSource = dataSources.first(where: { $0.orientation == targetOrientation })
                    ?? dataSources.first(where: { $0.orientation == .front })
                    ?? dataSources.first
                if let source = preferredSource {
                    if let patterns = source.supportedPolarPatterns {
                        if patterns.contains(.cardioid) {
                            try? source.setPreferredPolarPattern(.cardioid)
                        } else if patterns.contains(.subcardioid) {
                            try? source.setPreferredPolarPattern(.subcardioid)
                        }
                    }
                    try? builtInMic.setPreferredDataSource(source)
                }
            }
        }

        if audioSession.isInputGainSettable {
            try? audioSession.setInputGain(1.0)
        }
    }

    private func computeRelativePtsUs(from sampleBuffer: CMSampleBuffer) -> UInt64 {
        let rawPts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPts.isValid && rawPts.isNumeric else { return 0 }

        clockLock.lock()
        if !baseClockTime.isValid {
            baseClockTime = rawPts
        }
        let origin = baseClockTime
        clockLock.unlock()

        let delta = CMTimeSubtract(rawPts, origin)
        guard delta.isValid && delta.isNumeric else { return 0 }
        let scaled = CMTimeConvertScale(delta, timescale: 1_000_000, method: .roundHalfAwayFromZero)
        return scaled.value >= 0 ? UInt64(scaled.value) : 0
    }

    private func resetBaseClock() {
        clockLock.lock()
        baseClockTime = .invalid
        clockLock.unlock()
    }

    private static func findDevice(for lens: CameraLens) -> AVCaptureDevice? {
        switch lens {
        case .ultraWide:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .telephoto:
            return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    private static func selectBestFormat(
        for device: AVCaptureDevice,
        width: Int32,
        height: Int32,
        fps: Double
    ) -> AVCaptureDevice.Format? {
        let matching = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let isNV12 = CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let supportsFps = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps && fps <= $0.maxFrameRate
            }
            return isNV12 && dims.width == width && dims.height == height && supportsFps
        }
        return matching.first
    }

    private static func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    private static func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .undetermined:
                return await withCheckedContinuation { continuation in
                    AVAudioApplication.requestRecordPermission { granted in
                        continuation.resume(returning: granted)
                    }
                }
            default:
                return false
            }
        } else {
            return false
        }
    }
}

extension CaptureManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let ptsUs = computeRelativePtsUs(from: sampleBuffer)

        if output === videoOutput {
            onVideoFrame?(sampleBuffer, ptsUs)
        } else if output === audioOutput {
            if let converted = audioConverter.convert(sampleBuffer: sampleBuffer), !converted.isEmpty {
                markAudioSample()
                let pcmData = autoGain.process(converted)
                onAudioChunk?(pcmData, ptsUs)
                if let onAudioLevel {
                    let now = CFAbsoluteTimeGetCurrent()
                    if (now - lastAudioLevelReportTime) >= 0.1 {
                        lastAudioLevelReportTime = now
                        let peak = AudioPcmConverter.computePeakLevel(pcmS16Le: pcmData)
                        onAudioLevel(peak)
                    }
                }
            }
        }
    }
}
