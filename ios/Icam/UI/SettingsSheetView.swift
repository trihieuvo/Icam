import SwiftUI

public struct SettingsSheetView: View {
    @ObservedObject var viewModel: IcamViewModel
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: IcamViewModel) {
        self.viewModel = viewModel
    }

    private var bitrateBinding: Binding<Double> {
        Binding(
            get: { Double(viewModel.bitrateBps) / 1_000_000.0 },
            set: { viewModel.updateBitrate(mbps: $0) }
        )
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Video & Mã hoá H.264") {
                    Picker("Độ phân giải / FPS", selection: Binding(
                        get: { viewModel.activePreset },
                        set: { viewModel.selectPreset($0) }
                    )) {
                        ForEach(VideoPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Bitrate mục tiêu")
                            Spacer()
                            Text(String(format: "%.1f Mbps", Double(viewModel.bitrateBps) / 1_000_000.0))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: bitrateBinding, in: 2.0...16.0, step: 0.5)
                        HStack(spacing: 8) {
                            ForEach([4.0, 6.0, 10.0, 14.0], id: \.self) { mbps in
                                Button("\(Int(mbps))M") {
                                    viewModel.updateBitrate(mbps: mbps)
                                }
                                .buttonStyle(.bordered)
                                .tint(abs(Double(viewModel.bitrateBps) / 1_000_000.0 - mbps) < 0.3 ? .accentColor : .secondary)
                            }
                        }
                        .font(.caption.weight(.medium))
                    }

                    Picker("Hướng xoay hình", selection: Binding(
                        get: { viewModel.orientation },
                        set: { viewModel.setOrientation($0) }
                    )) {
                        ForEach(StreamOrientation.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                }

                Section("Camera") {
                    Toggle("Khoá lấy nét & phơi sáng (AE/AF Lock)", isOn: Binding(
                        get: { viewModel.focusExposureLocked },
                        set: { viewModel.setFocusExposureLocked($0) }
                    ))

                    Toggle("Lật gương camera trước", isOn: Binding(
                        get: { viewModel.mirrorFrontCamera },
                        set: { viewModel.setMirrorFront($0) }
                    ))

                    Button {
                        viewModel.requestKeyframe()
                    } label: {
                        Label("Gửi lại Keyframe (SPS/PPS + IDR)", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Section("Âm thanh (48 kHz Mono PCM)") {
                    Toggle("Bật thu Micro", isOn: Binding(
                        get: { viewModel.audioEnabled },
                        set: { viewModel.setAudioEnabled($0) }
                    ))

                    Picker("Chế độ Micro", selection: Binding(
                        get: { viewModel.audioMode },
                        set: { viewModel.setAudioMode($0) }
                    )) {
                        ForEach(AudioMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!viewModel.audioEnabled)
                }

                Section("Kết nối Wi-Fi & USB") {
                    LabeledContent("Wi-Fi LAN") {
                        Text(verbatim: "\(viewModel.wifiIPAddress):\(viewModel.portText)")
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }
                    LabeledContent("Bonjour") {
                        Text(
                            verbatim: viewModel.isBonjourActive
                                ? "\(StreamServer.bonjourServiceType) (Đang phát)"
                                : "Tắt (dùng USB / nhập IP)"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    LabeledContent("Cáp USB") {
                        Text(verbatim: "usbmuxd → port \(viewModel.portText)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Thống kê luồng") {
                    LabeledContent("FPS thực tế") {
                        Text(String(format: "%.1f fps", viewModel.telemetry.fps))
                            .monospacedDigit()
                    }
                    LabeledContent("Bitrate phát") {
                        Text(formatBitrate(viewModel.telemetry.bitrateBps))
                            .monospacedDigit()
                    }
                    LabeledContent("Khung video đã gửi") {
                        Text("\(viewModel.telemetry.sentVideoFrames)")
                            .monospacedDigit()
                    }
                    LabeledContent("Khung bỏ qua (backpressure)") {
                        Text("\(viewModel.telemetry.droppedFrames)")
                            .monospacedDigit()
                    }
                }
            }
            .navigationTitle("Cài đặt Icam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func formatBitrate(_ bps: Int) -> String {
        if bps >= 1_000_000 {
            return String(format: "%.2f Mbps", Double(bps) / 1_000_000.0)
        }
        return "\(bps / 1000) kbps"
    }
}
