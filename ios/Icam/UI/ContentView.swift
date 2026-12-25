import SwiftUI
import UIKit

public struct ContentView: View {
    @ObservedObject var viewModel: IcamViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showBlackoutHint = true

    public init(viewModel: IcamViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            // Edge-to-edge live camera preview (with dark studio backdrop on Simulator).
            CameraPreviewBackdrop(viewModel: viewModel)
                .ignoresSafeArea()

            // Floating Liquid Glass HUD
            if !viewModel.dimScreenEnabled {
                VStack(spacing: 0) {
                    topStatusBar
                        .padding(.horizontal, 14)
                        .padding(.top, 10)

                    Spacer()

                    if hasStatusBanner {
                        statusBanner
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                    }

                    bottomControlDock
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                }
                .transition(.opacity)
            }

            // OLED Dim / Blackout overlay — double-tap anywhere to restore.
            if viewModel.dimScreenEnabled {
                blackoutOverlay
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(viewModel.dimScreenEnabled)
        .animation(.easeInOut(duration: 0.22), value: viewModel.dimScreenEnabled)
        .animation(.easeInOut(duration: 0.18), value: viewModel.zoomFactor > 1.05)
        .sheet(isPresented: $viewModel.isSettingsPresented) {
            SettingsSheetView(viewModel: viewModel)
        }
        .onAppear {
            viewModel.onAppear()
        }
        .onDisappear {
            viewModel.onDisappear()
        }
        .onChange(of: scenePhase) { _, newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
    }

    // MARK: - Top Floating Status Bar

    private var topStatusBar: some View {
        LiquidGlassContainer(spacing: 10) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    connectionStatusPill

                    Spacer(minLength: 4)

                    if viewModel.isServerRunning {
                        telemetryPill
                    }

                    Button {
                        triggerHaptic(.light)
                        showBlackoutHint = true
                        viewModel.setDimScreen(true)
                        scheduleHintFade()
                    } label: {
                        Image(systemName: "moon.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Bật chế độ tối màn hình")
                    .icamGlassCapsule(interactive: true)
                }

                // Compact network address, device health & USB hint bar
                HStack(spacing: 6) {
                    Button {
                        triggerHaptic(.light)
                        viewModel.copyAddressToPasteboard()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: viewModel.didCopyAddress ? "checkmark.circle.fill" : "wifi")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(viewModel.didCopyAddress ? .green : .cyan)
                            Text(
                                verbatim: viewModel.didCopyAddress
                                    ? "Đã chép"
                                    : "\(viewModel.wifiIPAddress):\(viewModel.portText)"
                            )
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .icamGlassCapsule(interactive: true)

                    Spacer(minLength: 2)

                    if viewModel.isThermalWarning {
                        thermalWarningBadge
                    }

                    if let battery = viewModel.batteryPercent {
                        batteryBadge(percent: battery)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "cable.connector")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.8))
                        Text(verbatim: "USB :\(viewModel.portText)")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .icamGlassCapsule(interactive: false)
                }
            }
        }
    }

    private var connectionStatusPill: some View {
        let (dotColor, labelText) = statusPresentation
        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .shadow(color: dotColor.opacity(0.75), radius: 4)
            Text(labelText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .icamGlassCapsule(interactive: false)
    }

    private var thermalWarningBadge: some View {
        let isCritical = viewModel.thermalState == .critical
        return HStack(spacing: 4) {
            Image(systemName: "flame.fill")
                .font(.caption2.weight(.bold))
            Text(isCritical ? "Quá nhiệt" : "Nóng")
                .font(.caption2.weight(.bold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .icamGlassTintedCapsule(
            tint: isCritical ? .red : .orange,
            interactive: false
        )
        .accessibilityLabel(isCritical ? "Cảnh báo quá nhiệt" : "Cảnh báo thiết bị nóng")
    }

    private func batteryBadge(percent: Int) -> some View {
        let color: Color = percent <= 20 ? .red : (percent <= 40 ? .yellow : .green)
        return HStack(spacing: 4) {
            Image(systemName: batterySymbolName(for: percent))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
            Text("\(percent)%")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(.white.opacity(0.92))
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .icamGlassCapsule(interactive: false)
        .accessibilityLabel("Pin \(percent) phần trăm")
    }

    private var telemetryPill: some View {
        HStack(spacing: 6) {
            Text(String(format: "%.0f fps", viewModel.telemetry.fps))
                .monospacedDigit()
            Text("•")
                .foregroundStyle(.white.opacity(0.45))
            Text(formatTelemetryBitrate(viewModel.telemetry.bitrateBps))
                .monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .icamGlassCapsule(interactive: false)
    }

    // MARK: - Bottom Floating Control Dock

    private var bottomControlDock: some View {
        LiquidGlassContainer(spacing: 12) {
            VStack(spacing: 10) {
                // Active zoom badge (tap to reset back to 1.0x)
                if viewModel.zoomFactor > 1.05 {
                    Button {
                        triggerHaptic(.light)
                        viewModel.resetZoom()
                    } label: {
                        HStack(spacing: 4) {
                            Text(String(format: "%.1fx", viewModel.zoomFactor))
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .accessibilityLabel("Đặt lại zoom về 1x")
                    .icamGlassCapsule(interactive: true)
                    .transition(.scale.combined(with: .opacity))
                }

                // Lens selector capsule (auto-hides lenses missing on device)
                if !viewModel.availableLenses.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(viewModel.availableLenses) { lens in
                            let isSelected = viewModel.activeLens == lens
                            Button {
                                triggerHaptic(.light)
                                viewModel.selectLens(lens)
                            } label: {
                                Text(lens.shortLabel)
                                    .font(.caption.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? .black : .white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background {
                                        if isSelected {
                                            Capsule().fill(.white)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                    .icamGlassCapsule(interactive: true)
                }

                // Primary control bar
                HStack(spacing: 8) {
                    // RAW 48kHz Mic toggle with live level meter
                    Button {
                        triggerHaptic(.light)
                        viewModel.toggleAudio()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: viewModel.audioEnabled ? "mic.fill" : "mic.slash.fill")
                                .font(.subheadline.weight(.semibold))
                            if viewModel.audioEnabled {
                                AudioLevelBars(level: viewModel.audioPeakLevel)
                            }
                            Text(viewModel.audioMode == .raw ? "48k" : "VC")
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(viewModel.audioEnabled ? .white : .white.opacity(0.55))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                    }
                    .accessibilityLabel("Bật tắt Micro")
                    .icamGlassTintedCapsule(
                        tint: viewModel.audioEnabled ? .mint : .gray,
                        interactive: true
                    )

                    // Quality preset picker menu
                    Menu {
                        ForEach(VideoPreset.allCases) { preset in
                            Button {
                                triggerHaptic(.light)
                                viewModel.selectPreset(preset)
                            } label: {
                                if preset == viewModel.activePreset {
                                    Label(preset.displayName, systemImage: "checkmark")
                                } else {
                                    Text(preset.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(viewModel.activePreset.displayName)
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                    }
                    .icamGlassCapsule(interactive: true)

                    Spacer(minLength: 0)

                    // Start / Stop Server button
                    Button {
                        triggerHaptic(.medium)
                        viewModel.toggleServer()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: viewModel.isServerRunning ? "stop.fill" : "play.fill")
                                .font(.caption.weight(.bold))
                            Text(viewModel.isServerRunning ? "Dừng" : "Phát")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .tint(viewModel.isServerRunning ? .red : .blue)
                    .icamGlassButtonStyle(prominent: true)

                    // Settings sheet button
                    Button {
                        triggerHaptic(.light)
                        viewModel.isSettingsPresented = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                    }
                    .accessibilityLabel("Mở cài đặt")
                    .icamGlassCapsule(interactive: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .icamGlassRect(cornerRadius: 28, interactive: false)
            }
        }
    }

    // MARK: - Banners & Blackout Overlay

    private var hasStatusBanner: Bool {
        if case .permissionDenied = viewModel.captureStatus {
            return true
        }
        return viewModel.lastErrorMessage != nil
    }

    private var statusBanner: some View {
        Group {
            if case .permissionDenied = viewModel.captureStatus {
                HStack(spacing: 10) {
                    Image(systemName: "camera.badge.ellipsis")
                        .foregroundStyle(.orange)
                    Text("Cần cấp quyền Camera để truyền hình ảnh.")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Cài đặt") {
                        viewModel.openSystemSettings()
                    }
                    .font(.caption.weight(.bold))
                    .icamGlassButtonStyle(prominent: false)
                }
                .padding(12)
                .icamGlassRect(cornerRadius: 18)
            } else if let error = viewModel.lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .lineLimit(4)
                    Spacer()
                    Button {
                        viewModel.lastErrorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .padding(12)
                .icamGlassRect(cornerRadius: 18)
            }
        }
    }

    private var blackoutOverlay: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.4))
                Text("Đang tối màn hình tiết kiệm pin")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.5))
                Text("Chạm 2 lần để thoát")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.35))
            }
            .opacity(showBlackoutHint ? 1.0 : 0.08)
            .animation(.easeOut(duration: 0.6), value: showBlackoutHint)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            triggerHaptic(.light)
            viewModel.setDimScreen(false)
        }
        .onTapGesture(count: 1) {
            showBlackoutHint = true
            scheduleHintFade()
        }
    }

    // MARK: - Helpers

    private var statusPresentation: (Color, String) {
        switch viewModel.connectionState {
        case .stopped:
            return (.gray, "Đã dừng")
        case .waiting:
            return (.orange, "Đang chờ kết nối")
        case .connected(let endpoint):
            return (.green, "Đã kết nối • \(endpoint)")
        case .failed:
            return (.red, "Lỗi kết nối")
        }
    }

    private func formatTelemetryBitrate(_ bps: Int) -> String {
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bps) / 1_000_000.0)
        }
        return "\(bps / 1000) kbps"
    }

    private func batterySymbolName(for percent: Int) -> String {
        switch percent {
        case 88...100: return "battery.100percent"
        case 63...87: return "battery.75percent"
        case 38...62: return "battery.50percent"
        case 13...37: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func scheduleHintFade() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            showBlackoutHint = false
        }
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }
}

private struct CameraPreviewBackdrop: View {
    @ObservedObject var viewModel: IcamViewModel

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.07, blue: 0.12),
                    Color(red: 0.09, green: 0.14, blue: 0.22),
                    Color(red: 0.04, green: 0.05, blue: 0.09),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if case .simulatorFallback = viewModel.captureStatus {
                VStack(spacing: 10) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("Camera Preview (Simulator)")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.65))
                    Text(verbatim: "Giao thức v\(PacketHeader.protocolVersion) • Port \(viewModel.portText)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                }
            } else {
                CameraPreviewView(
                    session: viewModel.captureSession,
                    orientation: viewModel.orientation,
                    currentZoomFactor: viewModel.zoomFactor,
                    onTapToFocus: { layerPoint, devicePoint in
                        viewModel.focusAndExpose(layerPoint: layerPoint, devicePoint: devicePoint)
                    },
                    onPinchZoomChanged: { desiredZoom in
                        viewModel.setZoomFactor(desiredZoom)
                    }
                )
                .overlay {
                    if let indicator = viewModel.focusIndicator, !viewModel.dimScreenEnabled {
                        FocusReticleView()
                            .id(indicator.id)
                            .position(x: indicator.point.x, y: indicator.point.y)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
        }
    }
}

private struct AudioLevelBars: View {
    let level: Float

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                let factor = barScale(for: index)
                Capsule()
                    .fill(index == 1 && level > 0.85 ? Color.orange : Color.mint)
                    .frame(width: 2.5, height: 14 * factor)
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.09), value: level)
    }

    private func barScale(for index: Int) -> CGFloat {
        let normalized = CGFloat(max(0.0, min(1.0, level)))
        let weights: [CGFloat] = [0.72, 1.0, 0.64]
        let floor: CGFloat = 0.24
        return min(1.0, floor + normalized * weights[index] * (1.0 - floor))
    }
}

private struct FocusReticleView: View {
    @State private var scale: CGFloat = 1.24
    @State private var opacity: Double = 0.96

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.clear)
                .frame(width: 72, height: 72)
                .icamGlassCapsule(interactive: false)
                .mask {
                    Circle()
                        .strokeBorder(lineWidth: 6)
                }

            Circle()
                .strokeBorder(Color.yellow.opacity(0.95), lineWidth: 1.8)
                .frame(width: 72, height: 72)
                .shadow(color: .black.opacity(0.45), radius: 6)

            Circle()
                .fill(Color.yellow.opacity(0.85))
                .frame(width: 5, height: 5)
        }
        .scaleEffect(scale)
        .opacity(opacity)
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                scale = 1.0
            }
            withAnimation(.easeOut(duration: 0.45).delay(0.75)) {
                opacity = 0.0
            }
        }
    }
}
