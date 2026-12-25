# AGENTS.md

## Phạm vi dự án

Repo `Icam` phát triển ứng dụng iOS native biến iPhone thành camera và micro ảo cho máy tính.
Phần daemon/server chạy trên Linux đã được tách sang repo riêng **`trihieuvo/Icam-server`**.

## Nguyên tắc làm việc

- Không duy trì file `.xcodeproj` thủ công trong git; mọi thay đổi cấu hình dự án iOS ghi trong `ios/project.yml` (XcodeGen).
- Giữ deployment target iOS `17.0` và bọc mọi API Liquid Glass của iOS 26/27+ bằng `#if compiler(>=6.2)` + `if #available(iOS 26.0, *)` kèm fallback `.ultraThinMaterial` để CI biên dịch xanh trên mọi Xcode runner.
- Mọi thay đổi định dạng gói tin hoặc thông điệp điều khiển JSON giữa iOS và PC phải cập nhật đồng thời `docs/PROTOCOL.md`, `ios/Icam/Protocol/` kèm unit tests trong `ios/IcamTests/` — và phối hợp đồng bộ với repo `trihieuvo/Icam-server`.
- Không chạy build nặng trên máy Linux cục bộ; kiểm thử iOS Simulator và đóng gói unsigned IPA chạy qua `.github/workflows/ios.yml`.
- Viết commit ngắn gọn theo chủ đề bằng tiếng Việt, không ghi AI là đồng tác giả.
