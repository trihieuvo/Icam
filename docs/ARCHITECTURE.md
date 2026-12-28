# Kiến trúc và Tech Stack

Tài liệu này mô tả kiến trúc tổng thể giữa ứng dụng iOS (`trihieuvo/Icam`) và máy chủ phía máy tính Linux (`trihieuvo/Icam-server`).

## 1. Luồng dữ liệu tổng thể

```text
+----------------------------------+          USB (usbmuxd)          +----------------------------------------+
|       iPhone App (Icam)          |  =============================> |     Linux Daemon (Icam-server / Rust)  |
|                                  |         hoặc Wi-Fi LAN          |                                        |
|  AVCaptureSession                |       TCP :54321 (_icam._tcp)   |  icam-core                             |
|   ├── Video -> VideoToolbox H264 |  ----[ Header + H.264 NAL ]---> |   ├── Demux & Jitter Buffer            |
|   ├── Audio -> PCM 48kHz mono    |  ----[ Header + Audio PCM ]---> |   └── A/V Sync (PTS)                   |
|   └── Control <-> JSON UTF-8     |  <---[ Lệnh chỉnh camera ]----> |                                        |
+----------------------------------+                                 |  icam-linux                            |
                                                                     |   ├── Video -> FFmpeg -> v4l2loopback  |
                                                                     |   └── Audio -> PipeWire Virtual Source |
                                                                     +----------------------------------------+
```

## 2. Tech stack đã chốt

| Thành phần | Lựa chọn | Lý do |
|---|---|---|
| App iOS (`trihieuvo/Icam`) | **Swift + SwiftUI (Liquid Glass iOS 26/27+) + AVFoundation + VideoToolbox + Network** | Truy cập trực tiếp phần cứng camera, đổi ống kính mượt, nén H.264 phần cứng ít nóng máy, giao diện native hiện đại |
| Quản lý project iOS | **XcodeGen (`ios/project.yml`)** | Không có máy Mac local nên sinh `.xcodeproj` tự động trên CI giúp dễ sửa cấu trúc file từ Linux |
| Server phía PC (`trihieuvo/Icam-server`) | **Rust** | Tách repo độc lập, gọn nhẹ, ít RAM, biên dịch một file thực thi duy nhất, dễ mở rộng sang Windows |
| Giao thức truyền | **Custom framing 24-byte trên TCP cổng `54321` + Bonjour `_icam._tcp`** | Chạy thống nhất trên cả cáp USB (`usbmuxd` nối thẳng TCP tới cổng `54321`) và Wi-Fi LAN, dễ kiểm soát độ trễ |
| Định dạng video | **H.264 Annex-B (`VTCompressionSession`)** | Độ trễ thấp (`RealTime=true`, `AllowFrameReordering=false`), chèn SPS/PPS trước IDR |
| Định dạng âm thanh | **Raw PCM 48 kHz mono S16LE (`PcmS16Le`)** | Cực nhẹ CPU, độ trễ gần như 0 ms, có tuỳ chọn `raw` (`.videoRecording`) hoặc `voice_chat` (`.voiceChat`), cả hai đều qua `AudioAutoGain` |
| Xuất video / audio trên Linux | **`v4l2loopback` + PipeWire Virtual Source** | Triển khai bên repo `trihieuvo/Icam-server` |

## 3. Phân lớp trong ứng dụng iOS

- `Protocol/`: `PacketHeader.swift` (24-byte big-endian) và `ControlMessage.swift` (JSON UTF-8).
- `Codec/`: `AnnexBFormatter.swift` (thuần Swift, unit test độc lập) và `H264HardwareEncoder.swift` (`VTCompressionSession`).
- `Capture/`: `AudioPcmConverter.swift` (`AVAudioConverter` + helper thuần Swift) và `CaptureManager.swift` (`AVCaptureSession`, đồng bộ `CMClock`).
- `Transport/`: `StreamServer.swift` (`NWListener` TCP cổng `54321`, `noDelay = true`, Bonjour `_icam._tcp`, frame reader chịu phân mảnh TCP, backpressure drop non-keyframe + xin keyframe mới).
- `UI/`: `LiquidGlassCompat.swift` (bọc `#if compiler(>=6.2)` + `if #available(iOS 26.0, *)` + fallback `.ultraThinMaterial`), `CameraPreviewView.swift`, `ContentView.swift`, `SettingsSheetView.swift`.
- `App/`: `IcamApp.swift` và `IcamViewModel.swift` điều phối giữa capture, encoder, server và UI.
