# Kế hoạch phát triển Icam

Từ giai đoạn này, dự án tách thành hai repo độc lập:
- **`trihieuvo/Icam`** (repo này): ứng dụng iOS native.
- **`trihieuvo/Icam-server`**: daemon phía máy tính Linux (Rust, `v4l2loopback`, PipeWire) và mở rộng Windows sau này.

## Giai đoạn 0: Khung dự án, giao thức cơ bản và CI

- [x] Chốt đặc tả giao thức nhị phân 24-byte big-endian (`docs/PROTOCOL.md`, `PacketHeader.swift`).
- [x] Dựng GitHub Actions CI cho iOS (`ios.yml`) tự chọn Xcode mới nhất, chạy unit test trên Simulator và đóng gói unsigned IPA.
- [x] Tách Linux server sang repo riêng `trihieuvo/Icam-server`.
- [x] Chốt kiến trúc và tech stack (`docs/ARCHITECTURE.md`).

## Giai đoạn 1: Ứng dụng iOS v1 (Liquid Glass + Video/Audio/Control thực chiến)

- [x] Giao diện native Liquid Glass (iOS 26/27+) kèm fallback `.ultraThinMaterial` cho iOS 17–18.
- [x] Camera preview toàn màn hình, chuyển đổi ống kính linh hoạt (`0.5x`, `1x`, `2x/3x`, `Front` — tự ẩn ống kính không có).
- [x] Nén H.264 phần cứng độ trễ thấp bằng `VTCompressionSession` + bộ chuyển đổi Annex-B thuần Swift.
- [x] Thu âm RAW PCM 48 kHz mono S16LE (hoặc chế độ lọc ồn `.voiceChat`), đồng bộ `CMClock` PTS micro-giây chung với video.
- [x] Máy chủ TCP cổng `54321` (`TCP_NODELAY`, Bonjour `_icam._tcp`) dùng chung cho cả Wi-Fi LAN và cáp USB (`usbmuxd`).
- [x] Kênh điều khiển JSON hai chiều (`hello`, `set_camera`, `set_video`, `set_audio`, `set_dim_screen`, `request_keyframe`, `status`).
- [x] Chế độ tối màn hình (Dim/Blackout) chạm 2 lần để thoát và giữ màn hình không tự tắt khi stream.
- [x] Bộ unit test thuần Swift (`PacketHeaderTests`, `ControlMessageTests`, `AnnexBFormatterTests`, `AudioPcmConverterTests`).
- [ ] Kiểm chứng build CI xanh trên GitHub Actions và sideload thử trên iPhone thật.

## Giai đoạn 2: Tích hợp đầu cuối với `trihieuvo/Icam-server`

- [ ] Kết nối Wi-Fi LAN từ `Icam-server` tới cổng `54321` trên iPhone, giải mã H.264 bằng FFmpeg và xuất `v4l2loopback`.
- [ ] Kết nối có dây USB qua `usbmuxd` nối thẳng tới cổng `54321` trên iPhone (độ trễ mục tiêu < 60 ms ở 1080p60).
- [ ] Nhận luồng PCM 48 kHz mono vào PipeWire Virtual Source kèm jitter buffer & đồng bộ A/V.
- [ ] Gửi lệnh điều khiển hai chiều từ CLI/GUI máy tính về iPhone.

## Giai đoạn 3: Tối ưu thực tế & mở rộng

- [ ] Tự động kết nối lại mượt mà khi đổi mạng hoặc rút/cắm cáp USB.
- [ ] Cân nhắc bổ sung tuỳ chọn HEVC/H.265 hoặc Opus khi cần tiết kiệm băng thông Wi-Fi.
- [ ] Theo dõi nhiệt độ/pin và tự động gợi ý hạ bitrate/FPS khi máy quá nóng.
