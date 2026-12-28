# Icam

Ứng dụng iOS native biến iPhone thành camera và micro độ trễ thấp cho máy tính Linux (và định hướng mở rộng sang Windows).

> Phía máy tính Linux (daemon Rust, giải mã H.264, `v4l2loopback`, PipeWire) đã được tách sang repo riêng: **[`trihieuvo/Icam-server`](https://github.com/trihieuvo/Icam-server)**.

## Tính năng chính trên iOS

- Giao diện native **Liquid Glass** (iOS 26/27+: `GlassEffectContainer`, `.glassEffect(...)`, `.buttonStyle(.glass)` / `.glassProminent`) kèm fallback `.ultraThinMaterial` sắc nét trên iOS 17–18.
- Quay camera toàn màn hình (`AVCaptureVideoPreviewLayer`), hỗ trợ đổi ống kính linh hoạt (`0.5x`, `1x`, `2x/3x`, `Front` — tự động ẩn ống kính máy không có).
- Nén phần cứng **H.264** độ trễ thấp bằng `VTCompressionSession` (Annex-B, `RealTime=true`, `AllowFrameReordering=false`, tự chèn SPS/PPS trước IDR, hỗ trợ đổi bitrate và yêu cầu keyframe từ xa).
- Thu âm **RAW PCM 48 kHz mono S16LE** (hoặc chế độ lọc ồn `.voiceChat`), đồng bộ `CMClock` PTS micro-giây chung với video. Tự khuếch đại giọng nhỏ (tối đa 12 lần) và tự dựng lại micro nếu ngừng nhận tiếng quá 3 giây.
- Truyền dữ liệu qua TCP cổng `54321` (`TCP_NODELAY`), phát quảng bá Bonjour `_icam._tcp` — dùng chung cho cả **Wi-Fi LAN** và cáp **USB (`usbmuxd`)**.
- Chế độ tối màn hình (**Dim/Blackout**) tiết kiệm pin và giảm nóng máy khi stream dài (chạm 2 lần để thoát).
- Giữ màn hình không tự tắt khi đang stream (`isIdleTimerDisabled = true`).

## Cấu trúc thư mục

```text
Icam/
├── .github/workflows/ios.yml  # CI macOS: chọn Xcode mới nhất, XcodeGen, unit test, unsigned IPA
├── docs/                      # Kế hoạch, kiến trúc, đặc tả giao thức, hướng dẫn sideload
└── ios/                       # Ứng dụng iOS native (Swift/SwiftUI, AVFoundation, VideoToolbox, Network)
    ├── project.yml            # Cấu hình dự án XcodeGen (deployment target iOS 17.0)
    ├── Icam/
    │   ├── App/               # IcamApp, IcamViewModel
    │   ├── Capture/           # CaptureManager, AudioPcmConverter
    │   ├── Codec/             # AnnexBFormatter, H264HardwareEncoder
    │   ├── Protocol/          # PacketHeader (24-byte big-endian), ControlMessage (JSON)
    │   ├── Transport/         # StreamServer (NWListener TCP + Bonjour + backpressure)
    │   ├── UI/                # LiquidGlassCompat, CameraPreviewView, ContentView, SettingsSheetView
    │   └── Resources/         # Info.plist, Assets.xcassets (AppIcon, AccentColor)
    └── IcamTests/             # Unit tests chạy trên iOS Simulator
```

## Tài liệu chính

- Kế hoạch từng giai đoạn: [docs/PLAN.md](docs/PLAN.md)
- Kiến trúc tổng thể: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Đặc tả giao thức khung & Control JSON: [docs/PROTOCOL.md](docs/PROTOCOL.md)
- Cách cài bản IPA không ký lên iPhone từ Linux: [docs/IOS_SIDELOAD.md](docs/IOS_SIDELOAD.md)

## Build & Kiểm thử

Vì repo phát triển chính trên Linux, toàn bộ build, test iOS Simulator và đóng gói file `Icam-<version>-ios-unsigned.ipa` được chạy tự động qua GitHub Actions (`macos-latest`, tự chọn bản Xcode mới nhất có sẵn trên runner).
